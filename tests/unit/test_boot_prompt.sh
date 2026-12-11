#!/bin/bash
# Unit test: boot reaches the interactive prompt within 5 seconds (issue #27).
#
# Runs the default image (PID 1 init + EL0 shell service, #53) with no
# input, polls the serial log for the "sh> " prompt, and reports the
# measured boot-to-prompt time. The same binary and kernel sources serve
# both platforms; this checks the QEMU build only.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_boot_prompt =="

make --no-print-directory PLATFORM=qemu build >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

start=$(date +%s%N)
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.elf </dev/null >"$log" 2>&1  200>&-&
qpid=$!

found=0
for _ in $(seq 1 100); do
    if grep -qF "sh> " "$log" 2>/dev/null; then
        found=1
        break
    fi
    sleep 0.05
done
end=$(date +%s%N)

kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

elapsed_ms=$(( (end - start) / 1000000 ))

if [ "$found" -ne 1 ]; then
    echo "  MISSING: sh> prompt within 5 s"
    echo "--- serial log ---"
    sed 's/\r$//' "$log" 2>/dev/null || true
    echo "RESULT: FAIL"
    exit 1
fi

echo "  ok: prompt after ${elapsed_ms} ms"

if [ "$elapsed_ms" -ge 5000 ]; then
    echo "  FAIL: boot-to-prompt ${elapsed_ms} ms exceeds the 5000 ms budget"
    echo "RESULT: FAIL"
    exit 1
fi

# The shell must be interactive: its banner precedes the prompt.
if grep -qF "sh: EL0 shell ready" "$log"; then
    echo "  ok: shell banner"
else
    echo "  MISSING: shell banner"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (prompt in ${elapsed_ms} ms, budget 5000 ms)"
