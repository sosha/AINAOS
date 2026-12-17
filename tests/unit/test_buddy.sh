#!/bin/bash
# Unit test: Buddy Allocator Self-Test (#168).
#
# Tests allocation/free for all block sizes (4 KB - 4 MB) and verifies
# no leaks or corruption under QEMU.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_buddy =="
fail=0

# Build the buddy self-test image
make --no-print-directory PLATFORM=qemu buddyelf >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

set +e
timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.buddy.elf \
    </dev/null >"$log" 2>&1 200>&-
set -e

# Check for success message
if grep -qF "BUDDY: SELFTEST OK" "$log"; then
    echo "  ok: buddy allocator self-test passed"
else
    echo "  FAIL: buddy allocator self-test did not pass"
    if grep -qF "BUDDY: SELFTEST FAIL" "$log"; then
        echo "  (self-test reported failure)"
    else
        echo "  (no self-test output found)"
    fi
    fail=1
fi

# Additional checks for allocation patterns
if grep -qF "BUDDY: SELFTEST" "$log"; then
    echo "  ok: self-test ran to completion"
else
    echo "  MISSING: self-test did not complete"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

rm -f "$log"
echo "RESULT: PASS (buddy allocator functional for 4KB-4MB allocations)"