#!/bin/bash
# Unit test: IRQ handler safety (regression test for issues #96 and #97).
#
# Boots the QEMU payload with exception logging and checks that:
#   - the timer PPI keeps firing (periodic tick, not just one interrupt),
#   - the interrupted tasks keep running with intact registers (T1/T2 output
#     continues through every IRQ), and
#   - no data abort is taken.
#
# A handler that switched tasks with task_yield inside the ISR, or that failed
# to save/restore the full context, corrupts or stops the task stream.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_irq_handler =="

make --no-print-directory PLATFORM=qemu build >/dev/null

log=$(mktemp)
ilog=$(mktemp)
trap 'rm -f "$log" "$ilog"' EXIT

set +e
timeout 3 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -d int -D "$ilog" \
    -kernel build/ainaos.qemu.elf >"$log" 2>&1
set -e

t1=$(grep -o 'T1 ' "$log" | wc -l)
t2=$(grep -o 'T2 ' "$log" | wc -l)
irqs=$(grep -c 'Taking exception 5' "$ilog" || true)
aborts=$(grep -c 'Data Abort' "$ilog" || true)

# >50 ticks in ~3 s proves the timer is periodic (a one-shot handler gives 1,
# issue #97); <2000 rules out an interrupt storm (issue #78 — 100 Hz is ~300 in
# 3 s). >100 T1/T2 each proves the interrupted tasks resumed correctly rather
# than being corrupted or abandoned by the ISR.
if [ "$irqs" -gt 50 ] && [ "$irqs" -lt 2000 ] && \
        [ "$t1" -gt 100 ] && [ "$t2" -gt 100 ] && [ "$aborts" -eq 0 ]; then
    echo "RESULT: PASS (IRQs=$irqs T1=$t1 T2=$t2 aborts=$aborts)"
    exit 0
fi

echo "RESULT: FAIL (IRQs=$irqs T1=$t1 T2=$t2 aborts=$aborts)"
exit 1
