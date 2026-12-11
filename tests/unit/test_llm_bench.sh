#!/bin/bash
# Unit test: `llm bench [n]` sustained tok/s harness (#70).
#
# Boots the kernshell image in QEMU and drives the EL1 shell:
#   - demo (embedded weights): `llm bench` (default 32) and `llm bench 0`
#     (falls back to 32 since 0 would mean normal mode) must each generate
#     exactly 32 yield-free continuation tokens (gen= length 32), with
#     rate= > 0 reported by the daemon's SHM_TOKS.
#   - one-shot semantics: a normal `llm status` after a bench in the same
#     boot must be back in normal mode (gen= length 8, the normal cap).
#   - scaled presets (small/medium/large loaded at PA 0x58100000):
#     `llm bench 16` generates 16 tokens; reported tok/s must be strictly
#     ordered small > medium > large (same step count, cost ~ params).
# No kernel panic may occur in any boot.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_llm_bench =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu kernshell >/dev/null

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Globals set by parse_reply / bench_run.
BENCH_RATE=-1;  BENCH_GENLEN=-1
BENCH2_RATE=-1; BENCH2_GENLEN=-1

# parse_reply <logfile>: sets BENCH_RATE / BENCH_GENLEN from the last
# "rate=<n> tok/s reply=... gen=..." daemon reply line in the log.
parse_reply() {
    local line gen
    BENCH_RATE=-1; BENCH_GENLEN=-1
    line=$(grep -F "tok/s reply=" "$1" 2>/dev/null | tail -n1)
    if [ -n "$line" ]; then
        BENCH_RATE=$(printf '%s' "$line" | sed -n 's/.*rate=\([0-9][0-9]*\).*/\1/p')
        gen=$(printf '%s' "$line" | sed -n 's/.* gen=\(.*\)/\1/p' | tr -d '\r')
        BENCH_GENLEN=${#gen}
        if [ -z "$BENCH_RATE" ]; then BENCH_RATE=-1; fi
    fi
    return 0
}

# bench_run <label> <bin|""> <cmd> [cmd2]
# Boots QEMU (external weights loader iff bin non-empty), sends <cmd>
# (and optionally <cmd2> after it, same boot), parsing each reply.
bench_run() {
    local label=$1 bin=$2 cmd=$3 cmd2=${4:-}
    local sh_log="$tmp/$label.log" sh_fifo="$tmp/$label.fifo"
    BENCH_RATE=-1; BENCH_GENLEN=-1; BENCH2_RATE=-1; BENCH2_GENLEN=-1

    mkfifo "$sh_fifo"
    exec 3<>"$sh_fifo"
    if [ -n "$bin" ]; then
        qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
            -device "loader,file=$bin,addr=0x58100000" \
            -nographic -nic none -kernel build/ainaos.qemu.kshell.elf \
            <"$sh_fifo" >"$sh_log" 2>&1  200>&-&
    else
        qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
            -nographic -nic none -kernel build/ainaos.qemu.kshell.elf \
            <"$sh_fifo" >"$sh_log" 2>&1  200>&-&
    fi
    local spid=$!

    local i p before
    for i in $(seq 1 100); do
        if grep -qF 'AINAOS> ' "$sh_log" 2>/dev/null; then break; fi
        sleep 0.1
    done

    sh_send() {
        local s=$1 ch
        before=$(grep -oF 'AINAOS> ' "$sh_log" 2>/dev/null | wc -l | tr -d ' ')
        while [ -n "$s" ]; do
            ch=${s:0:1}
            printf '%s' "$ch" >&3
            sleep 0.01
            s=${s#?}
        done
        printf '\r' >&3
        for i in $(seq 1 600); do
            p=$(grep -oF 'AINAOS> ' "$sh_log" 2>/dev/null | wc -l | tr -d ' ')
            if [ "$p" -gt "$before" ]; then return 0; fi
            sleep 0.1
        done
        return 1
    }

    sh_send "$cmd" || bad "$label: '$cmd' timed out"
    parse_reply "$sh_log"
    local rate1=$BENCH_RATE genlen1=$BENCH_GENLEN

    if [ -n "$cmd2" ]; then
        sh_send "$cmd2" || bad "$label: '$cmd2' timed out"
        parse_reply "$sh_log"
        BENCH2_RATE=$BENCH_RATE; BENCH2_GENLEN=$BENCH_GENLEN
        BENCH_RATE=$rate1; BENCH_GENLEN=$genlen1
    fi

    if grep -qF "AINAOS PANIC" "$sh_log"; then
        bad "$label: kernel panicked"
        cat "$sh_log"
    fi

    exec 3>&- 2>/dev/null || true
    kill "$spid" 2>/dev/null || true
    wait "$spid" 2>/dev/null || true
}

check_bench() { # <label> <expect-genlen> <rate> <genlen>
    local label=$1 expect=$2 rate=$3 genlen=$4
    if [ "$genlen" = "$expect" ]; then
        ok "$label: genlen=$genlen as expected"
    else
        bad "$label: genlen=$genlen != expected $expect"
    fi
    if [ "$rate" -gt 0 ]; then
        ok "$label: tok/s rate=$rate > 0"
    else
        bad "$label: tok/s rate=$rate not > 0"
    fi
}

# --- Demo preset (embedded weights) ---------------------------------------
bench_run demo "" "llm bench" "llm status"
check_bench "demo llm bench (default 32)" 32 "$BENCH_RATE" "$BENCH_GENLEN"
check_bench "demo llm status after bench (normal cap)" 8 "$BENCH2_RATE" "$BENCH2_GENLEN"

bench_run demo0 "" "llm bench 0"
check_bench "demo llm bench 0 (fallback 32)" 32 "$BENCH_RATE" "$BENCH_GENLEN"

# --- Scaled presets: bench 16 + tok/s ordering -----------------------------
declare -A rates
for name in small medium large; do
    bin="$tmp/$name.bin"
    python3 tools/gen_tiny_llm.py --scale "$name" --bin "$bin" >"$tmp/$name.genlog" 2>&1 \
        || { bad "$name: generation failed"; continue; }
    bench_run "$name" "$bin" "llm bench 16"
    check_bench "$name llm bench 16" 16 "$BENCH_RATE" "$BENCH_GENLEN"
    rates[$name]=$BENCH_RATE
done

if [ "${rates[small]:-0}" -gt "${rates[medium]:-0}" ] \
   && [ "${rates[medium]:-0}" -gt "${rates[large]:-0}" ] \
   && [ "${rates[large]:-0}" -gt 0 ]; then
    ok "tok/s ordering small(${rates[small]}) > medium(${rates[medium]}) > large(${rates[large]})"
else
    bad "tok/s ordering violated: small=${rates[small]:-} medium=${rates[medium]:-} large=${rates[large]:-}"
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (llm bench sustained tok/s harness, one-shot #70)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
