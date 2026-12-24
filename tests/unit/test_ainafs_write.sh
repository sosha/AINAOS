#!/bin/bash
# Unit test: AINA-FS write path (#34).
#
# Builds the AFS self-test image (make afsselfelf): QEMU build with
# fs/ainafs/ainafs.S linked in and -DAFS_SELFTEST. boot/start.S points
# the RAM MMC stub (hal/mmc_stub_qemu.S) at 0x46000000 and runs
# afs_write_selftest(), which mounts a fresh mkfs_aina image, then
# creates big.bin and exercises direct + single-indirect + double-
# indirect write allocation, partial overwrite/read-modify-write,
# read-back, unlink (tree free) and reuse of freed blocks via a
# second file at the ind2 offset.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_ainafs_write =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 2048 FS blocks (8 MiB) to match the self-test mount (16384 sectors);
# 512 inodes => 32 inode-table blocks, first data block at 34.
python3 tools/mkfs_aina.py --blocks 2048 --inodes 512 --out "$tmp/fs.img" >/dev/null

make --no-print-directory afsselfelf >/dev/null

log="$tmp/afsself.log"
timeout 30 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$tmp/fs.img,addr=0x46000000" \
    -nographic -nic none -kernel build/ainaos.afsself.elf \
    </dev/null >"$log" 2>&1 || true 200>&-

for pat in \
    "case0 mount ok" \
    "partition/block bounds ok" \
    "case1 create ok" \
    "case2 write-direct ok" \
    "case3 write-ind1 ok" \
    "case4 write-ind2 ok" \
    "case5 overwrite-head ok" \
    "case6 read-direct ok" \
    "case7 read-ind1 ok" \
    "case8 read-ind2 ok" \
    "case9 unlink ok" \
    "case10 reuse-ind2 ok" \
    "AFS-SELFTEST: PASS"
do
    if grep -qF "$pat" "$log"; then
        ok "$pat"
    else
        bad "missing '$pat'"
    fi
done

if grep -qF "FAIL" "$log"; then
    bad "self-test reported a failure"
    cat "$log"
fi

# The silicon image must carry the same fixed write path (4 KiB helpers).
make --no-print-directory PLATFORM=mt6795 build >/dev/null
for sym in afs_read_fs_block afs_write_fs_block afs_alloc_block afs_free_block; do
    if aarch64-linux-gnu-nm build/ainaos.mt6795.elf | grep -qE " $sym$"; then
        ok "mt6795 image has $sym"
    else
        bad "mt6795 image missing $sym"
    fi
done

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (AINA-FS mount/create/write direct+ind1+ind2/read/unlink/reuse #34)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
