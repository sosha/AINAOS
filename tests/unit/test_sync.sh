#!/bin/bash
# Unit test: synchronization primitives and semaphore block/wake (#212).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then
    exec 200>/tmp/ainaos-qemu.lock
    flock 200
fi

echo "== test_sync =="
make --no-print-directory PLATFORM=qemu syncelf >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT
set +e
timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.sync.elf \
    </dev/null >"$log" 2>&1 200>&-
status=$?
set -e

check() {
    if grep -qF "$1" "$log"; then
        echo "  ok: $1"
    else
        echo "  MISSING: $1"
        return 1
    fi
}

fail=0
check "SYNC_SEM_WAKE: waiter resumed after post" || fail=1
check "SYNC_PASS" || fail=1
if grep -qF "SYNC_FAIL" "$log"; then
    echo "  UNEXPECTED: synchronization self-test reported FAIL"
    fail=1
fi
if [ "$status" -ne 0 ] && [ "$status" -ne 124 ]; then
    echo "  QEMU exited unexpectedly with status $status"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (atomic, spinlock, mutex, semaphore wake)"
