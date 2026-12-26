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

# Run the comprehensive MM self-test, which allocates/exhausts/frees every
# buddy order and exercises slab-cache create/alloc/free and error handling.
make --no-print-directory PLATFORM=qemu mmelf >/dev/null
mm_log=$(mktemp)
trap 'rm -f "$mm_log"' EXIT
set +e
timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M -nographic -nic none -kernel build/ainaos.qemu.mm.elf </dev/null >"$mm_log" 2>&1 200>&-
set -e
if grep -qF "MM-SELFTEST: PASS" "$mm_log" && ! grep -qF "MM-SELFTEST: FAIL" "$mm_log"; then
    echo "  ok: all buddy orders and slab-cache tests passed"
else
    echo "  FAIL: all-order buddy/slab self-test failed"
    sed 's/\r$//' "$mm_log"
    fail=1
fi

# Verify the allocator links on MT6795 and stays inside the code budgets.
make --no-print-directory PLATFORM=mt6795 build >/dev/null
for sym in mm_init buddy_init buddy_alloc buddy_free kmem_cache_create kmem_cache_alloc kmem_cache_free; do
    if aarch64-linux-gnu-nm build/ainaos.mt6795.elf | grep -qE " $sym$"; then
        echo "  ok: MT6795 image exports $sym"
    else
        echo "  FAIL: MT6795 image missing $sym"
        fail=1
    fi
done

size_tmp=$(mktemp -d)
trap 'rm -f "$mm_log"; rm -rf "$size_tmp"' EXIT
aarch64-linux-gnu-gcc -c kernel/mm/buddy.S -o "$size_tmp/buddy.o"
aarch64-linux-gnu-gcc -c kernel/mm/slab.S -o "$size_tmp/slab.o"
buddy_hex=$(aarch64-linux-gnu-objdump -h "$size_tmp/buddy.o" | awk '$2 == ".text" { print $3; exit }')
slab_hex=$(aarch64-linux-gnu-objdump -h "$size_tmp/slab.o" | awk '$2 == ".text" { print $3; exit }')
buddy_bytes=$(python3 -c 'import sys; print(int(sys.argv[1], 16))' "$buddy_hex")
slab_bytes=$(python3 -c 'import sys; print(int(sys.argv[1], 16))' "$slab_hex")
if [ "$buddy_bytes" -lt 2048 ]; then
    echo "  ok: buddy code size ${buddy_bytes}B (<2 KiB)"
else
    echo "  FAIL: buddy code size ${buddy_bytes}B exceeds 2 KiB"
    fail=1
fi
if [ "$((buddy_bytes + slab_bytes))" -lt 4096 ]; then
    echo "  ok: buddy+slab code size $((buddy_bytes + slab_bytes))B (<4 KiB)"
else
    echo "  FAIL: buddy+slab code size $((buddy_bytes + slab_bytes))B exceeds 4 KiB"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "RESULT: FAIL"
    exit 1
fi
echo "RESULT: PASS (buddy orders, slab cache API, code budget, MT6795 link)"
