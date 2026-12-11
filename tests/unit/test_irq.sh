#!/bin/bash
# Unit test: IRQ handler safety (regression test for issues #96, #97, #76, #98).
#
# Boots the QEMU payload under the GIC configurations named in issues #76/#98
# (default `virt`, `virt,gic-version=2` and the security-aware `virt,secure=on`)
# with exception logging and checks that for each one:
#   - the timer PPI keeps firing (periodic tick, not just one interrupt),
#   - the interrupted tasks keep running with intact registers (T1/T2 output
#     continues through every IRQ), and
#   - no data abort is taken.
#
# A handler that switched tasks with task_yield inside the ISR, or that failed
# to save/restore the full context, corrupts or stops the task stream.
# `secure=on` boots at EL3; the payload must drop to non-secure EL1 and program
# the secure-owned GIC group/PMR state, or the PPI is never delivered (#98).
#
# The T1/T2 streams come from the scheduler demo image (the default image now
# boots the interactive shell); both share the same kernel and IRQ code.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_irq_handler =="

make --no-print-directory PLATFORM=qemu scheddemo >/dev/null

log=$(mktemp)
ilog=$(mktemp)
trap 'rm -f "$log" "$ilog"' EXIT

fail=0

run_case() {
    machine="$1"

    : >"$log"
    : >"$ilog"
    set +e
    timeout 2 qemu-system-aarch64 -M "$machine" -cpu cortex-a53 -m 512M \
        -nographic -nic none -d int -D "$ilog" \
        -kernel build/ainaos.qemu.scheddemo.elf </dev/null >"$log" 2>&1 200>&-
    set -e

    t1=$(grep -o 'T1 ' "$log" | wc -l)
    t2=$(grep -o 'T2 ' "$log" | wc -l)
    irqs=$(grep -c 'Taking exception 5' "$ilog" || true)
    aborts=$(grep -c 'Data Abort' "$ilog" || true)

    # >30 ticks in ~2 s proves the timer is periodic (a one-shot handler gives
    # 1, issue #97); <2000 rules out an interrupt storm (issue #78 — 100 Hz is
    # ~200 in 2 s). >100 T1/T2 each proves the interrupted tasks resumed
    # correctly rather than being corrupted or abandoned by the ISR.
    if [ "$irqs" -gt 30 ] && [ "$irqs" -lt 2000 ] && \
            [ "$t1" -gt 100 ] && [ "$t2" -gt 100 ] && [ "$aborts" -eq 0 ]; then
        echo "  $machine: PASS (IRQs=$irqs T1=$t1 T2=$t2 aborts=$aborts)"
    else
        echo "  $machine: FAIL (IRQs=$irqs T1=$t1 T2=$t2 aborts=$aborts)"
        fail=1
    fi
}

run_case "virt"
run_case "virt,gic-version=2"
run_case "virt,secure=on"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (periodic timer on every GIC configuration)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
