#!/bin/bash
# Unit test: scheduler acceptance (#24).
#
# Part 1 (normal image): two cooperative tasks alternate visibly, and a
# task_sleep call with IRQs still masked falls back to udelay instead of
# parking forever (2026-12-17 hardware no-boot regression).
# Part 2 (core self-test image): each task holds distinct values in x19-x28
# across 500 switches, checks uptime never goes backwards, and sleeps 50 ms to
# prove the timer-driven wake path works. The task table must list both tasks
# with state and stack usage.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_sched =="
fail=0

# --- Part 1: visible alternation (scheduler demo image) ----------------
make --no-print-directory PLATFORM=qemu scheddemo >/dev/null

log1=$(mktemp)
set +e
timeout 3 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -display none -serial stdio -nic none \
    -kernel build/ainaos.qemu.scheddemo.elf </dev/null >"$log1" 2>&1 200>&-
set -e

t1=$(grep -o 'T1 ' "$log1" | wc -l)
t2=$(grep -o 'T2 ' "$log1" | wc -l)
if [ "$t1" -gt 10 ] && [ "$t2" -gt 10 ]; then
    echo "  ok: tasks alternate (T1=$t1 T2=$t2)"
else
    echo "  FAIL: no alternation (T1=$t1 T2=$t2)"
    fail=1
fi
rm -f "$log1"

# Early-boot task_sleep regression (2026-12-17 hardware no-boot): the
# SCHED_DEMO path calls task_sleep with IRQs still masked; the udelay
# fallback must let boot proceed and print the marker.
log1b=$(mktemp)
set +e
timeout 3 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -display none -serial stdio -nic none \
    -kernel build/ainaos.qemu.scheddemo.elf </dev/null >"$log1b" 2>&1 200>&-
set -e
if grep -q "SLPGUARD" "$log1b"; then
    echo "  ok: task_sleep with IRQs masked falls back to udelay (SLPGUARD)"
else
    echo "  FAIL: task_sleep parked with IRQs masked (no SLPGUARD)"
    fail=1
fi

# --- Part 2: register/time/sleep stress (core self-test image) --------
make --no-print-directory PLATFORM=qemu coreelf >/dev/null

log2=$(mktemp)
set +e
timeout 12 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.core.elf \
    </dev/null >"$log2" 2>&1 200>&-
set -e

check() {
    if grep -qF "$1" "$log2"; then
        echo "  ok: $1"
    else
        echo "  MISSING: $1"
        fail=1
    fi
}

check "SCHED-SELFTEST: task 1 regs ok time ok sleep ok"
check "SCHED-SELFTEST: task 2 regs ok time ok sleep ok"
check "SCHED-SELFTEST: PASS"

if grep -Eq 'task 1 (RUNNING|EXITED)' "$log2" && \
   grep -Eq 'task 2 (RUNNING|EXITED)' "$log2"; then
    echo "  ok: task table lists both tasks with a state"
else
    echo "  MISSING: task table rows for tasks 1 and 2"
    fail=1
fi

if grep -Eq 'used=0x[1-9a-fA-F]' "$log2"; then
    echo "  ok: task table reports non-zero stack usage"
else
    echo "  MISSING: non-zero stack usage in the task table"
    fail=1
fi

if grep -qF "SCHED-SELFTEST: FAIL" "$log2"; then
    echo "  UNEXPECTED: scheduler self-test reported FAIL"
    fail=1
fi

# --- Part 3: sync primitive acceptance tests (#171) ------------------------
# Tests the SYNC_SELFTEST image which exercises atomic ops, spinlocks,
# mutexes, and semaphores in the sync.S implementation.
make --no-print-directory PLATFORM=qemu syncelf >/dev/null

log3=$(mktemp)
set +e
timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.sync.elf \
    </dev/null >"$log3" 2>&1 200>&-
set -e

# check returns non-zero on failure, sets fail=1
check_sync() {
    if grep -qF "$1" "$log3"; then
        echo "  ok: $1"
    else
        echo "  MISSING: $1"
        fail=1
    fi
}

check_sync "SYNC-TEST"
check_sync "atomic ok"
check_sync "fetch_add ok"
check_sync "spinlock ok"
check_sync "mutex ok"
check_sync "sem ok"
check_sync "PASS"

if grep -qF "FAIL" "$log3"; then
    echo "  UNEXPECTED: sync self-test reported FAIL"
    fail=1
fi

rm -f "$log3"

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log3"
    echo "RESULT: FAIL"
    exit 1
fi

rm -f "$log3"
rm -f "$log2"
rm -f "$log1b"
echo "RESULT: PASS (alternation, masked-IRQ sleep guard, register/time/sleep stress, task table, sync primitives)"
