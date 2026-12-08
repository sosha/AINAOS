#!/bin/bash
# 10-minute tick-stability soak for issue #23. Opt-in: `make timer-soak`.
#
# The image is built with -DCORE_SELFTEST -DTIMER_SOAK, so it waits 600 s in
# wfi with the timer IRQ enabled, then prints expected vs actual tick counts.
# Acceptance: drift within 1% of elapsed time.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

elf="${1:-build/ainaos.qemu.soak.elf}"

echo "== timer_soak (10 min) =="
echo "  image: $elf"

log=$(mktemp)
trap 'rm -f "$log"' EXIT

# The test finishes at ~601 s; 640 s leaves room for a loaded host.
set +e
timeout 640 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel "$elf" </dev/null >"$log" 2>&1
set -e

tline=$(grep -m1 'TIMER-SELFTEST: ticks' "$log" || true)
if [ -z "$tline" ]; then
    echo "  MISSING: ticks line"
    echo "--- serial log (tail) ---"
    sed 's/\r$//' "$log" | tail -20
    echo "RESULT: FAIL"
    exit 1
fi

eh=$(printf '%s\n' "$tline" | sed -n 's/.*expected=0x\([0-9a-fA-F]*\).*/\1/p')
ah=$(printf '%s\n' "$tline" | sed -n 's/.*actual=0x\([0-9a-fA-F]*\).*/\1/p')
exp=$((16#$eh))
act=$((16#$ah))
tol=$((exp / 100))
diff=$((act - exp))
[ "$diff" -lt 0 ] && diff=$(( -diff ))

echo "  expected=$exp actual=$act drift=$diff tolerance=$tol"

if [ "$diff" -le "$tol" ]; then
    echo "RESULT: PASS (tick drift within 1% over 10 minutes)"
    exit 0
fi

echo "RESULT: FAIL (tick drift exceeds 1%)"
exit 1
