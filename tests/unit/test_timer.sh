#!/bin/bash
# Unit test: timer acceptance (#23).
#
# Builds the core self-test image (-DCORE_SELFTEST) and checks two acceptance
# criteria from issue #23:
#   - udelay(1000000) is close to one second (udelay takes microseconds)
#   - g_tick_counter tracks CNTPCT to within 1% over a 2 s window
#
# The 10-minute version of the second check is the opt-in `make timer-soak`.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_timer_acceptance =="

make --no-print-directory PLATFORM=qemu coreelf >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

set +e
timeout 12 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.core.elf \
    </dev/null >"$log" 2>&1 200>&-
set -e
# 124 = timeout: expected, the payload parks after the self-test.

fail=0

# --- udelay(1,000,000 us) should be ~1 s -------------------------------
uline=$(grep -m1 'TIMER-SELFTEST: udelay' "$log" || true)
if [ -z "$uline" ]; then
    echo "  MISSING: udelay line"
    fail=1
else
    dh=$(printf '%s\n' "$uline" | sed -n 's/.*delta_ns=0x\([0-9a-fA-F]*\).*/\1/p')
    fh=$(printf '%s\n' "$uline" | sed -n 's/.*freq=0x\([0-9a-fA-F]*\).*/\1/p')
    d=$((16#$dh))
    f=$((16#$fh))
    # Allow 0.9-1.2 s: QEMU busy-waits are subject to host scheduling.
    if [ "$d" -ge 900000000 ] && [ "$d" -le 1200000000 ]; then
        echo "  ok: udelay(1000000) = $d ns (freq $f Hz)"
    else
        echo "  FAIL: udelay(1000000) = $d ns, expected ~1e9"
        fail=1
    fi
fi

# --- tick counter must track elapsed time within 1% --------------------
tline=$(grep -m1 'TIMER-SELFTEST: ticks' "$log" || true)
if [ -z "$tline" ]; then
    echo "  MISSING: ticks line"
    fail=1
else
    eh=$(printf '%s\n' "$tline" | sed -n 's/.*expected=0x\([0-9a-fA-F]*\).*/\1/p')
    ah=$(printf '%s\n' "$tline" | sed -n 's/.*actual=0x\([0-9a-fA-F]*\).*/\1/p')
    exp=$((16#$eh))
    act=$((16#$ah))
    tol=$((exp / 100))
    [ "$tol" -lt 2 ] && tol=2
    diff=$((act - exp))
    [ "$diff" -lt 0 ] && diff=$(( -diff ))
    if [ "$diff" -le "$tol" ]; then
        echo "  ok: ticks expected=$exp actual=$act (drift $diff <= $tol)"
    else
        echo "  FAIL: ticks expected=$exp actual=$act (drift $diff > $tol)"
        fail=1
    fi
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (udelay is one second, ticks track time within 1%)"
