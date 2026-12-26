#!/bin/bash
# Unit test: scheduler acceptance (#24).
#
# Part 1 (normal image): masked-IRQ task_sleep returns, then two cooperative
# tasks alternate visibly.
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
if grep -qF "SLPGUARD" "$log1"; then
    echo "  ok: task_sleep returns with IRQs masked (SLPGUARD)"
else
    echo "  FAIL: masked-IRQ task_sleep did not return"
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

# --- Part 3: sync primitives and blocked semaphore wake (#211) ------------
make --no-print-directory PLATFORM=qemu syncelf >/dev/null
log3=$(mktemp)
set +e
timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.sync.elf \
    </dev/null >"$log3" 2>&1 200>&-
set -e
if grep -qF "SYNC_PASS" "$log3" && ! grep -qF "SYNC_FAIL" "$log3"; then
    echo "  ok: sync primitive and semaphore wake self-test"
else
    echo "  FAIL: sync primitive or semaphore wake self-test"
    sed 's/\r$//' "$log3"
    fail=1
fi
rm -f "$log3"

# --- Part 4: EL0 timer preemption --------------------------------------
make --no-print-directory PLATFORM=qemu preemptelf >/dev/null
log4=$(mktemp)
set +e
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.preempt.elf \
    </dev/null >"$log4" 2>&1 200>&-
set -e
if grep -qF "TIMER_PREEMPT_PASS" "$log4" && ! grep -qF "TIMER_PREEMPT_FAIL" "$log4"; then
    echo "  ok: timer wakes and preempts a CPU-bound EL0 task"
else
    echo "  FAIL: dedicated EL0 timer-preemption self-test"
    sed 's/\r$//' "$log4"
    fail=1
fi
rm -f "$log4"

# --- Part 5: shared-address-space user threads -------------------------
make --no-print-directory PLATFORM=qemu threadelf >/dev/null
log5=$(mktemp)
set +e
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.threads.elf \
    </dev/null >"$log5" 2>&1 200>&-
set -e
if grep -qF "THREADS_PASS" "$log5" && ! grep -qF "THREADS_FAIL" "$log5"; then
    echo "  ok: sibling user threads share data and join"
else
    echo "  FAIL: shared-address-space thread self-test"
    sed 's/\r$//' "$log5"
    fail=1
fi
rm -f "$log5"

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log3"
    echo "RESULT: FAIL"
    exit 1
fi

rm -f "$log3"
rm -f "$log2"
echo "RESULT: PASS (alternation, sleep guard, register/time/sleep stress, task table, sync, EL0 timer preemption, threads)"
