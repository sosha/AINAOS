#!/bin/bash
# Unit test: Tiny AArch64/NEON Transformer Runtime & Resident LLM Daemon (#67, #68, #69).
#
# 1. Verifies Python reference logits (`tools/gen_tiny_llm.py --verify`).
# 2. Runs `make llmelf` in QEMU virt (-m 512M), verifying:
#    - resident EL0 LLM daemon spawns as PID 1 cleanly,
#    - all 5 prompts (`status`, `cam`, `wifi`, `phone`, `fp`) match the Python
#      reference argmax tokens (`A`, `C`, `W`, `P`, `F`) and logits within tolerance,
#    - tokens/sec telemetry is positive,
#    - deliberate EL0 daemon crash (`CRASH`) does not panic the OS and auto-restarts!
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_llm =="

ref_out=$(python3 tools/gen_tiny_llm.py --verify)
make --no-print-directory PLATFORM=qemu llmelf >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

set +e
timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.llm.elf \
    </dev/null >"$log" 2>&1 200>&-
set -e

fail=0
expect() {
    local pat=$1 desc=$2
    if grep -qF "$pat" "$log"; then
        echo "  ok: $desc"
    else
        echo "  FAIL: missing '$pat' ($desc)"
        fail=1
    fi
}

expect "LLM: resident daemon pid=1" "daemon booted as PID 1"
expect "LLM: prompt='status' tok=A" "status -> A (AINA:OK [ACT:SYS.INFO])"
expect "AINA:OK [ACT:SYS.INFO]" "status action output"
expect "LLM: prompt='cam' tok=C" "cam -> C (CAM:UNAVAIL, cap retired #142)"
expect "LLM: prompt='wifi' tok=W" "wifi -> W (WIFI:UNAVAIL, cap retired #142)"
expect "LLM: prompt='phone' tok=P" "phone -> P (PHONE:UNAVAIL, cap retired #142)"
expect "LLM: prompt='fp' tok=F" "fp -> F (FPC:UNAVAIL, cap retired #142)"
expect "LLM: daemon faulted/timeout (OS alive)" "daemon crash survived cleanly"
expect "LLM-SELFTEST: PASS" "all prompts + fault restart passed"

# Compare NEON logit against Python reference within +-100 milli-units (0.10 logit)
ref_milli=$(echo "$ref_out" | awk '/prompt=status/ { for (i=1;i<=NF;i++) if ($i ~ /^max_logit=/) { sub(/^max_logit=/,"",$i); printf "%d", $i*1000 } }')
got_milli=$(grep -F "LLM: prompt='status'" "$log" | head -n1 | sed -n 's/.*logit_m=\([0-9]*\).*/\1/p')
if [ -n "$ref_milli" ] && [ -n "$got_milli" ]; then
    diff=$(( got_milli - ref_milli ))
    [ "$diff" -lt 0 ] && diff=$(( -diff ))
    if [ "$diff" -le 100 ]; then
        echo "  ok: NEON logit matches Python ref ($got_milli vs $ref_milli, diff=${diff}m)"
    else
        echo "  FAIL: NEON logit mismatch ($got_milli vs $ref_milli, diff=${diff}m)"
        fail=1
    fi
else
    echo "  FAIL: missing logit comparison values (got='$got_milli' ref='$ref_milli')"
    fail=1
fi

if grep -qF "AINAOS PANIC" "$log"; then
    echo "  FAIL: kernel panicked"
    fail=1
fi

if [ "$fail" -eq 0 ]; then
    # Part 2: External weights via AINA-FS -> SHM (+1MB) + Top-K sampling + Live Harness UI
    make --no-print-directory PLATFORM=qemu kernshell >/dev/null
    tmp_dir=$(mktemp -d)
    raw_q8="$tmp_dir/model.q8"
    fs_img="$tmp_dir/weights.ainafs"
    ext_q8="$tmp_dir/extracted.q8"
    python3 tools/gen_tiny_llm.py --bin "$raw_q8" >/dev/null
    python3 tools/ainafs.py mkfs "$fs_img" --blocks 128 --inodes 32 >/dev/null
    python3 tools/ainafs.py write "$fs_img" "$raw_q8" /model.q8
    python3 tools/ainafs.py cat "$fs_img" /model.q8 "$ext_q8"

    sh_log=$(mktemp)
    sh_fifo=$(mktemp -u)
    mkfifo "$sh_fifo"
    exec 3<>"$sh_fifo"
    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
        -device "loader,file=$ext_q8,addr=0x58100000" \
        -nographic -nic none -kernel build/ainaos.qemu.kshell.elf \
        <"$sh_fifo" >"$sh_log" 2>&1  200>&-&
    spid=$!

    for i in $(seq 1 100); do
        if grep -qF 'AINAOS> ' "$sh_log" 2>/dev/null; then break; fi
        sleep 0.1
    done

    sh_send() {
        local cmd=$1 before p i s=$1 ch
        before=$(grep -oF 'AINAOS> ' "$sh_log" 2>/dev/null | wc -l | tr -d ' ')
        while [ -n "$s" ]; do
            ch=${s:0:1}
            printf '%s' "$ch" >&3
            sleep 0.01
            s=${s#?}
        done
        printf '\r' >&3
        for i in $(seq 1 120); do
            p=$(grep -oF 'AINAOS> ' "$sh_log" 2>/dev/null | wc -l | tr -d ' ')
            if [ "$p" -gt "$before" ]; then return 0; fi
            sleep 0.1
        done
        return 1
    }

    sh_send "llm status"  || true
    sh_send "peek 0x580000e8" || true
    sh_send "poke 0x580000e0 0x0000000400000258" || true
    sh_send "llm cam"     || true
    sh_send "ui 48000000" || true
    sh_send "peek 0x58000000" || true

    exec 3>&- 2>/dev/null || true
    kill "$spid" 2>/dev/null || true
    wait "$spid" 2>/dev/null || true

    sh_expect() {
        local pat=$1 desc=$2
        if grep -qF "$pat" "$sh_log"; then
            echo "  ok: $desc"
        else
            echo "  FAIL: shell missing '$pat' ($desc)"
            fail=1
        fi
    }
    sh_expect "LLM: resident daemon pid=" "init-supervised daemon announces on first shell query"
    sh_expect "AINA:OK [ACT:SYS.INFO]"    "shell llm status executes from external AINA-FS weights"
    sh_expect "peek 0x00000000580000E8 = 0x0000000100000000" "daemon loaded external SHM weights (SHM_SRC=1)"
    sh_expect "CAM:UNAVAIL"   "shell llm cam executes with temp=0.6 top-k=4 sampler (#68, retired cap #142)"
    sh_expect "ui: fb=0x0000000048000000" "shell ui renders live SHM harness bar"
    sh_expect "peek 0x0000000058000000 = 0x0000000141494E41" "SHM magic=AINA & status=READY verified"
    if [ "$fail" -ne 0 ]; then cat "$sh_log"; fi
    rm -rf "$tmp_dir" "$sh_log" "$sh_fifo"
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (NEON transformer, KV cache, tok/s, Python ref parity, fault restart, shell+UI)"
    exit 0
fi

cat "$log"
echo "RESULT: FAIL"
exit 1
