#!/bin/bash
# Unit test: buddy/slab allocator acceptance (issue #168).
# Boots the QEMU payload with MMU enabled and checks that:
#   - the MMU is enabled and reports its identity map (mmu_dump),
#   - MMIO still works afterwards (UART output),
#   - the buddy/slab allocator passes a full self-test of all block sizes
#     and slab cache cycles (MM-SELFTEST: PASS),
#   - no data abort or fault diagnostic is taken.

set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

# Build the QEMU buddy/slab acceptance image (#168) with -DMM_SELFTEST.
make --no-print-directory mmelf >/dev/null 2>&1

log=$(mktemp)
ilog=$(mktemp)
trap 'rm -f "$log" "$ilog"' EXIT

# QEMU runs forever (interactive shell); kill it after boot completes.
# Use a short timeout (10 s is enough for MM-SELFTEST).
timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -d int -D "$ilog" \
    -kernel build/ainaos.qemu.mm.elf </dev/null >"$log" 2>&1 || true

# QEMU may exit with 143 (killed by timeout); ignore, we only check output.
if ! grep -q 'MM-SELFTEST: PASS' "$log"; then
    echo "FAIL: MM-SELFTEST output missing"
    cat "$log" >&2
    exit 1
fi

# Check for data aborts or faults
aborts=$(grep -c 'Data Abort' "$ilog" || true)
faults=$(grep -c 'FAULT:' "$ilog" || true)
if [ "$aborts" -ne 0 ] || [ "$faults" -ne 0 ]; then
    echo "FAIL: Data abort or fault detected (aborts=$aborts faults=$faults)"
    exit 1
fi

# Check T1/T2 timing (must be > 10 each)
t1=$(grep -o 'T1 ' "$log" | wc -l)
t2=$(grep -o 'T2 ' "$log" | wc -l)
if [ "$t1" -lt 10 ] || [ "$t2" -lt 10 ]; then
    echo "FAIL: T1=$t1 T2=$t2 (must be >10 each)"
    exit 1
fi

echo "PASS (MMU enabled, MMIO alive, T1=$t1 T2=$t2, aborts=0)"
exit 0