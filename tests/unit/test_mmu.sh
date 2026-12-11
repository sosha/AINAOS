#!/bin/bash
# Unit test: MMU and caches (issue #20).
#
# Boots the QEMU payload with exception logging and checks that:
#   - the MMU is enabled and reports its identity map (mmu_dump),
#   - MMIO still works afterwards (UART output and the timer/GIC-driven T1/T2
#     streams only start after mmu_init, so a broken Device mapping would show
#     up as missing output or a data abort),
#   - no data abort or fault diagnostic is taken.
#
# The T1/T2 streams come from the scheduler demo image (the default image now
# boots the interactive shell). Both are built from the same kernel sources.
# The identity map must keep the first 1 GB Device-nGnRnE (GIC/UART) and the
# RAM blocks Normal WB; enabling SCTLR_EL1.M/C/I with a bad MAIR/TCR makes the
# first MMIO access after the switch fault.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_mmu_caches =="

make --no-print-directory PLATFORM=qemu scheddemo >/dev/null

log=$(mktemp)
ilog=$(mktemp)
trap 'rm -f "$log" "$ilog"' EXIT

set +e
timeout 2 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -d int -D "$ilog" \
    -kernel build/ainaos.qemu.scheddemo.elf </dev/null >"$log" 2>&1 200>&-
set -e

t1=$(grep -o 'T1 ' "$log" | wc -l)
t2=$(grep -o 'T2 ' "$log" | wc -l)
aborts=$(grep -c 'Data Abort' "$ilog" || true)
faults=$(grep -c 'FAULT:' "$log" || true)

if ! grep -q 'MMU: enabled (1GB blocks, Normal WB RAM, Device MMIO)' "$log"; then
    echo "  FAIL: mmu_dump output missing (MMU not enabled or UART mapping broken)"
    fail=1
elif [ "$t1" -lt 10 ] || [ "$t2" -lt 10 ]; then
    echo "  FAIL: tasks stopped after the MMU switch (T1=$t1 T2=$t2)"
    fail=1
elif [ "$aborts" -ne 0 ] || [ "$faults" -ne 0 ]; then
    echo "  FAIL: fault after enabling the MMU (aborts=$aborts faults=$faults)"
    fail=1
else
    echo "  PASS (MMU on, MMIO alive, T1=$t1 T2=$t2, aborts=0)"
    fail=0
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (MMU/caches enabled with working MMIO)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
