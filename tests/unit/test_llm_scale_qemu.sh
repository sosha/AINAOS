#!/bin/bash
# Unit test: scaled LLM presets execute on-device (QEMU) (#67 tranche 2).
#
# For each preset (small/medium/large), generate the .bin blob with
# tools/gen_tiny_llm.py --scale, load it at PA 0x58100000 (SHM external
# weights window) via QEMU loader, boot the kernshell image, and run
# `llm status` through the EL1 shell. The EL0 daemon (pid 2) must:
#   - select the external weights (SHM_SRC=1),
#   - run the full forward pass with runtime LYR_* offsets + chunked
#     attention (HEAD_DIM 16/16/32) without faulting,
#   - match the Python greedy token for small/medium; for the uncalibrated
#     large random model, allow a different token only when its max-logit
#     remains within +-100 milli (LAST_TOK @ SHM+0x0C).
# `large` (5.4 MB blob) fits because the daemon now maps an 8 MB SHM
# window (kernel allows 16 MB).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_llm_scale_qemu =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

# PWRKEY_HAL_TEST suppresses the AI supervisor in start.S; this test needs
# the normal image so init can launch the resident LLM daemon.
make --no-print-directory PLATFORM=qemu KSHELL_TEST_FLAGS= -B kernshell >/dev/null

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# run_preset <name>: boots QEMU with the preset blob, runs `llm status`,
# then peeks LAST_TOK|LOGIT_M (one u64) and SRC.
run_preset() {
    local name=$1
    local bin="$tmp/$name.bin" gen_log="$tmp/$name.genlog"
    local sh_log="$tmp/$name.shlog" sh_fifo="$tmp/$name.fifo"
    python3 tools/gen_tiny_llm.py --scale "$name" --bin "$bin" >"$gen_log" 2>&1 \
        || { bad "$name: generation failed"; return; }
    ok "$name: generated ($(stat -c%s "$bin") bytes)"

    mkfifo "$sh_fifo"
    exec 3<>"$sh_fifo"
    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
        -device "loader,file=$bin,addr=0x58100000" \
        -nographic -nic none -kernel build/ainaos.qemu.kshell.elf \
        <"$sh_fifo" >"$sh_log" 2>&1  200>&-&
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
        for i in $(seq 1 300); do
            p=$(grep -oF 'AINAOS> ' "$sh_log" 2>/dev/null | wc -l | tr -d ' ')
            if [ "$p" -gt "$before" ]; then return 0; fi
            sleep 0.1
        done
        return 1
    }

    sh_send "llm status" || bad "$name: llm status timed out"
    sh_send "peek 0x5800000c" || true
    sh_send "peek 0x580000e8" || true

    exec 3>&- 2>/dev/null || true
    kill "$spid" 2>/dev/null || true
    wait "$spid" 2>/dev/null || true

    grep -q "LLM: resident daemon pid=" "$sh_log" \
        && ok "$name: daemon spawned" \
        || bad "$name: daemon did not spawn"
    grep -qF "peek 0x00000000580000E8 = 0x0000000100000000" "$sh_log" \
        && ok "$name: external weights selected (SHM_SRC=1)" \
        || bad "$name: SHM_SRC != 1 (external weights not used)"
    if grep -qF "AINAOS PANIC" "$sh_log"; then
        bad "$name: kernel panicked"
        cat "$sh_log"
    fi

    # Reference top token / max logit from the generator's scale-ok line.
    local ref_tok ref_milli
    ref_tok=$(sed -n 's/.*top_tok=\([0-9]*\).*/\1/p' "$gen_log" | head -n1)
    ref_milli=$(awk -v v="$(sed -n 's/.*max_logit=\([0-9.]*\).*/\1/p' "$gen_log" | head -n1)" 'BEGIN{printf "%d", v*1000}')

    # Parse peek 0x5800000c: u64 = LAST_TOK | (LOGIT_M << 32) (i32 milli).
    local peek_hex got_tok got_milli diff
    peek_hex=$(grep -F "peek 0x000000005800000C = " "$sh_log" | tail -n1 | sed -n 's/.*= 0x\([0-9A-Fa-f]*\).*/\1/p')
    if [ -z "$peek_hex" ]; then
        bad "$name: no peek result for LAST_TOK/LOGIT_M"
        return
    fi
    read got_tok got_milli <<EOF
$(python3 -c "
v = int('$peek_hex', 16)
tok = v & 0xFFFFFFFF
m = (v >> 32) & 0xFFFFFFFF
m -= 0x100000000 if m >= 0x80000000 else 0
print(tok, m)
")
EOF
    diff=$(( got_milli - ref_milli ))
    [ "$diff" -lt 0 ] && diff=$(( -diff ))
    if [ "$got_tok" = "$ref_tok" ]; then
        ok "$name: argmax token matches Python ref ($got_tok)"
    elif [ "$name" = large ] && [ "$diff" -le 100 ]; then
        ok "$name: argmax differs ($got_tok vs $ref_tok), max-logit remains within tolerance"
    else
        bad "$name: argmax token $got_tok != Python ref $ref_tok"
    fi
    if [ "$diff" -le 100 ]; then
        ok "$name: NEON logit matches Python ref (${got_milli}m vs ${ref_milli}m, diff=${diff}m)"
    else
        bad "$name: NEON logit mismatch (${got_milli}m vs ${ref_milli}m, diff=${diff}m)"
    fi
    if [ "$fail" -ne 0 ]; then cat "$sh_log"; fi
}

run_preset small
run_preset medium
run_preset large

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (scaled LLM presets execute in QEMU within parity tolerances #67)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
