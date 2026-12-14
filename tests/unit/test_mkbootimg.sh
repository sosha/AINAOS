#!/usr/bin/env bash
# Unit test: tools/mkbootimg.py writes the classic Android boot image header.
#
# The offsets below are the ones Little Kernel actually parses. They were read
# back from the stock BLU Pure XL boot.img (see docs/bringup-log.md, 2026-11-30).
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

head -c 4096 /dev/zero | tr '\0' 'K' > "$tmp/kernel.bin"

python3 "$root/tools/mkbootimg.py" \
    --kernel "$tmp/kernel.bin" --out "$tmp/boot.img" > "$tmp/out.txt"

python3 - "$tmp/boot.img" <<'PY'
import struct
import sys

img = open(sys.argv[1], "rb").read()
assert img[:8] == b"ANDROID!", img[:8]


def u32(off):
    return struct.unpack_from("<I", img, off)[0]


checks = {
    "kernel_size": (8, 4096),
    "kernel_addr": (12, 0x40080000),
    "ramdisk_size": (16, 0),
    "ramdisk_addr": (20, 0x44000000),
    "second_size": (24, 0),
    "second_addr": (28, 0x40F00000),
    "tags_addr": (32, 0x4E000000),
    "page_size": (36, 2048),
    "header_version": (40, 0),
    "os_version": (44, 0),
}
for name, (off, want) in checks.items():
    got = u32(off)
    assert got == want, f"{name}: header has 0x{got:X}, expected 0x{want:X}"

assert img[48:58] == b"1442407219", img[48:58]
cmdline = b"bootopt=64S3,32N2,64N2"
assert img[64:64 + len(cmdline)] == cmdline, img[64:64 + len(cmdline)]
assert img[2048:2048 + 4096] == b"K" * 4096, "kernel not at page 1"
print("mkbootimg header layout OK")
PY

# Oversized payloads must be refused rather than truncated.
head -c $((17 * 1024 * 1024)) /dev/zero > "$tmp/huge.bin"
if python3 "$root/tools/mkbootimg.py" --kernel "$tmp/huge.bin" \
        --out "$tmp/huge.img" > /dev/null 2>&1; then
    echo "FAIL: 17 MiB payload was accepted" >&2
    exit 1
fi

echo "mkbootimg size limit OK"

# --mtk-gz-dtb wraps payload in gzip + valid FDT v17 tail for MediaTek LK.
python3 "$root/tools/mkbootimg.py" --mtk-gz-dtb \
    --kernel "$tmp/kernel.bin" --out "$tmp/boot-gz.img" > /dev/null
python3 - "$tmp/boot-gz.img" "$tmp/kernel.bin" <<'PY'
import struct, sys, zlib

img = open(sys.argv[1], "rb").read()
raw = open(sys.argv[2], "rb").read()
ksize = struct.unpack_from("<I", img, 8)[0]
kblob = img[2048:2048 + ksize]
dec = zlib.decompressobj(16 + zlib.MAX_WBITS)
assert dec.decompress(kblob) == raw, "gzip payload mismatch"
dtb = dec.unused_data
assert struct.unpack_from(">I", dtb, 0)[0] == 0xD00DFEED, "missing FDT magic"
assert struct.unpack_from(">I", dtb, 4)[0] == len(dtb), "bad FDT totalsize"
print("mkbootimg --mtk-gz-dtb OK")
PY

# An ELF is not a bootable kernel: LK jumps to the first byte, so packaging an
# ELF silently produces an image that never executes (2026-12-14 bring-up).
printf '\177ELF\002\001\001' > "$tmp/kernel.elf"
head -c 4096 /dev/zero >> "$tmp/kernel.elf"
if python3 "$root/tools/mkbootimg.py" --kernel "$tmp/kernel.elf" \
        --out "$tmp/elf.img" > /dev/null 2>"$tmp/elf.err"; then
    echo "FAIL: ELF payload was accepted" >&2
    exit 1
fi
grep -q "ELF" "$tmp/elf.err"

echo "mkbootimg ELF rejection OK"
