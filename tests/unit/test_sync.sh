#!/bin/bash
# Unit test: synchronization primitives (#171).
#
# Tests atomic operations, spinlocks, mutexes, and semaphores via the
# SYNC_SELFTEST image (make syncelf). The test exercises:
#   - Test 1: atomic_store / atomic_load round-trip
#   - Test 2: atomic_fetch_add (returns old value, updates atomically)
#   - Test 3: spinlock lock/unlock cycle
#   - Test 4: mutex lock/unlock on a fresh mutex
#   - Test 5: semaphore init/wait/post with blocking and wake
#
# The test runs in QEMU and checks for PASS/FAIL output from the kernel.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_sync_primitives =="

# Build the sync self-test image
make --no-print-directory PLATFORM=qemu syncelf >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

fail=0

# Run the sync self-test in QEMU
# Timeout 10 seconds - test should pass quickly but may spin on hardware
set +e
timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.sync.elf \
    </dev/null >"$log" 2>&1 200>&-
exit_code=$?
set -e

# check returns non-zero on failure, sets fail=1
check_passed() {
    if grep -qF "PASS" "$log"; then
        echo "  ok: sync primitives test PASS"
    else
        echo "  FAIL: sync primitives test did not report PASS"
        fail=1
    fi
}

check_ok() {
    expected="$1"
    if grep -q "$expected" "$log"; then
        echo "  ok: $expected"
    else
        echo "  MISSING: $expected"
        fail=1
    fi
}

# Check all atomic and sync primitive tests passed
# 124 = timeout: expected, the payload parks after the self-test.
if [ "$exit_code" -eq 124 ]; then
    : # expected: sync self-test parked after reporting
elif [ "$exit_code" -ne 0 ]; then
    echo "  QEMU exited with code $exit_code (expected 0 or 124)"
    fail=1
fi

# Part 1: atomic ops
check_passed
check_ok "atomic ok"
check_ok "fetch_add ok"

# Part 2: spinlock
check_ok "spinlock ok"

# Part 3: mutex
check_ok "mutex ok"

# Part 4: semaphore
check_ok "sem ok"
check_ok "sem_test"
check_ok "wait1"
check_ok "wait2"
check_ok "wait3"
check_ok "post"

# Verify the test did NOT fail
if grep -qF "FAIL" "$log"; then
    echo "  UNEXPECTED: sync test reported FAIL"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (atomic ops, spinlock, mutex, semaphore)"