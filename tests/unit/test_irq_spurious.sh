#!/bin/bash
# Unit test: unknown/spurious IRQ handling (issue #22).
#
# Builds the IRQ_SELFTEST image, which masks the timer, raises SGI 0 (an ID the
# dispatcher does not handle), and checks that exactly one interrupt is
# delivered, counted and EOId. A handler that locked up on an unexpected ID
# would never print the PASS line.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_irq_spurious =="

make --no-print-directory PLATFORM=qemu irqself >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

set +e
timeout 4 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.irqself.elf \
    </dev/null >"$log" 2>&1 200>&-
set -e

if grep -qF "IRQ-SELFTEST: unknown-ID count=1" "$log"; then
    echo "  ok: exactly one unknown IRQ delivered"
else
    echo "  FAIL: unexpected unknown-IRQ count"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

if grep -qF "IRQ-SELFTEST: PASS" "$log"; then
    echo "  ok: no lockup on an unknown IRQ"
else
    echo "  FAIL: handler did not complete"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (unknown IRQ acked, counted and EOId)"
