#!/bin/bash
# Runtime overlay coverage for nested lookup, merged readdir, lower-file
# copy-up + rename, and lower-only directory whiteouts (#184).
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

printf 'service worker-d\nservice worker-a\nservice worker-b\nservice worker-c\n' > "$tmp/init.conf"
printf 'lower-layer-marker\n' > "$tmp/lower.txt"
python3 tools/ainafs.py mkfs --blocks 2048 --inodes 512 "$tmp/fs.img" >/dev/null
python3 tools/ainafs.py write "$tmp/fs.img" "$tmp/init.conf" /init.conf >/dev/null
python3 tools/ainafs.py mkdir "$tmp/fs.img" /overlay-upper >/dev/null
python3 tools/ainafs.py mkdir "$tmp/fs.img" /nested >/dev/null
python3 tools/ainafs.py write "$tmp/fs.img" "$tmp/lower.txt" /nested/lower.txt >/dev/null
python3 tools/ainafs.py mkdir "$tmp/fs.img" /empty-dir >/dev/null
upper_ino=$(python3 tools/ainafs.py stat "$tmp/fs.img" /overlay-upper | awk '/^inode:/ {print $2}')
if [ "$upper_ino" != 4 ]; then
    echo "FAIL: expected deterministic upper inode 4, got $upper_ino"
    exit 1
fi

make --no-print-directory PLATFORM=qemu initovlfself >/dev/null
log="$tmp/overlay.log"
timeout 12 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$tmp/fs.img,addr=0x46000000" \
    -nographic -nic none -kernel build/ainaos.qemu.initfs.ovl.elf \
    </dev/null >"$log" 2>&1 || true 200>&-

if ! grep -qF "INIT: overlay runtime PASS" "$log"; then
    echo "FAIL: overlay runtime scenario did not pass"
    sed 's/\r$//' "$log"
    exit 1
fi
if grep -qF "INIT: overlay runtime FAIL" "$log" || grep -qiE 'undefined instruction|kernel panic|unhandled exception' "$log"; then
    echo "FAIL: overlay runtime faulted"
    sed 's/\r$//' "$log"
    exit 1
fi
echo "RESULT: PASS (nested create, readdir, copy-up rename, lower rmdir whiteout)"
