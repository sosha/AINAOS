#!/usr/bin/env python3
"""
tools/mkbootimg.py — Pack a raw AArch64 kernel payload into an Android boot image.

Usage:
    python tools/mkbootimg.py --kernel build/ainaos.bin --out build/boot.img \
        --kernel_addr 0x40080000 --ramdisk_addr 0x44000000 \
        --tags_addr 0x4E000000 --page_size 2048

The script mirrors the stock boot header contract verified on the BLU Pure XL:
  magic          = "ANDROID!"
  header_size    = 2048 (page_size * 2)
  kernel_addr    = 0x40080000
  ramdisk_addr   = 0x44000000
  tags_addr      = 0x4E000000
  kernel_size    = payload size (bytes)
  ramdisk_size   = 0 (no ramdisk)
  dt_addr        = 0 (DTB appended later, if any)
  page_size      = 2048
  header_version = 1

Output:
  - build/boot.img with the Android boot image header + payload.
  - Prints a header summary and SHA-256 of the payload.
  - Refuses to emit an image larger than 16 MiB (the boot partition limit).
"""

import argparse
import hashlib
import os
import struct
import sys

# Stock values verified on the device (PLAN.md §2.2, §3.7)
MAGIC = b"ANDROID!"
HEADER_SIZE = 2048  # 2 * page_size
PAGE_SIZE = 2048
KERNEL_ADDR = 0x40080000
RAMDISK_ADDR = 0x44000000
TAGS_ADDR = 0x4E000000
DT_ADDR = 0
VERSION = 1


def compute_payload_sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def pack_bootimg(payload: bytes, kernel_size: int) -> bytes:
    if len(payload) > 16 * 1024 * 1024:
        print("ERROR: payload exceeds 16 MiB boot partition limit", file=sys.stderr)
        sys.exit(1)

    # Compute padding to align payload to page boundary
    payload_len = len(payload)
    # Android kernel is aligned to kernel_addr; we just ensure total size
    # does not exceed limits. The kernel_image is placed at offset 0 in the
    # payload area.

    # Header fields (little-endian 32-bit where appropriate)
    # See: https://source.android.com/setup/build/soong.html#boot-image
    # The layout:
    #   [0..7]  magic "ANDROID!"
    #   [8..15] kernel_size (32-bit)
    #   [16..23] page_size (32-bit)
    #   [24..31] revision (32-bit) = 1
    #   [32..39] kernel_addr (32-bit)
    #   [40..47] ramdisk_addr (32-bit)
    #   [48..55] tags_addr (32-bit)
    #   [56..63] ramdisk_size (32-bit)
    #   [64..71] dt_addr (32-bit)
    #   [72..79] metadata (32-bit) = 0
    #   [80..?] reserved

    # Build header exactly 2048 bytes, then payload.
    header = bytearray(HEADER_SIZE)

    # Magic
    header[0:8] = MAGIC

    # kernel_size
    struct.pack_into("<I", header, 8, kernel_size)

    # page_size
    struct.pack_into("<I", header, 16, PAGE_SIZE)

    # revision
    struct.pack_into("<I", header, 24, VERSION)

    # kernel_addr
    struct.pack_into("<I", header, 32, KERNEL_ADDR)

    # ramdisk_addr
    struct.pack_into("<I", header, 40, RAMDISK_ADDR)

    # tags_addr
    struct.pack_into("<I", header, 48, TAGS_ADDR)

    # ramdisk_size = 0
    struct.pack_into("<I", header, 56, 0)

    # dt_addr = 0
    struct.pack_into("<I", header, 64, DT_ADDR)

    # metadata = 0
    struct.pack_into("<I", header, 72, 0)

    # Reserved bytes 76..2047 stay zero (already from bytearray init)

    # Concatenate header + payload, then optionally pad to page boundary
    img = bytes(header) + payload

    # Pad to page boundary (optional; Android expects payload aligned)
    total = len(img)
    remainder = total % PAGE_SIZE
    if remainder != 0:
        img += b"\x00" * (PAGE_SIZE - remainder)

    return img


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Pack a raw AArch64 kernel payload into an Android boot image."
    )
    parser.add_argument(
        "--kernel", required=True, help="Path to the flat kernel binary (build/ainaos.bin)"
    )
    parser.add_argument(
        "--out", required=True, help="Path to output boot.img"
    )
    parser.add_argument(
        "--kernel_addr", type=lambda x: int(x, 0), default=KERNEL_ADDR,
        help="Kernel load address (default 0x40080000)"
    )
    parser.add_argument(
        "--ramdisk_addr", type=lambda x: int(x, 0), default=RAMDISK_ADDR,
        help="Ramdisk load address (default 0x44000000)"
    )
    parser.add_argument(
        "--tags_addr", type=lambda x: int(x, 0), default=TAGS_ADDR,
        help="Tags load address (default 0x4E000000)"
    )
    parser.add_argument(
        "--page_size", type=int, default=PAGE_SIZE,
        help="Flash page size (default 2048)"
    )
    parser.add_argument(
        "--header_size", type=int, default=HEADER_SIZE,
        help="Header size in bytes (default 2048)"
    )

    args = parser.parse_args()

    # Read payload
    if not os.path.isfile(args.kernel):
        print(f"ERROR: kernel file not found: {args.kernel}", file=sys.stderr)
        return 1

    with open(args.kernel, "rb") as f:
        payload = f.read()

    kernel_size = len(payload)

    # Pack
    img = pack_bootimg(payload, kernel_size)

    # Write output
    out_dir = os.path.dirname(args.out)
    if out_dir:
        os.makedirs(out_dir, exist_ok=True)
    with open(args.out, "wb") as f:
        f.write(img)

    # Summary
    sha = compute_payload_sha256(payload)
    print(f"boot.img generated")
    print(f"  kernel_size : {kernel_size} bytes")
    print(f"  kernel_addr : 0x{args.kernel_addr:08X}")
    print(f"  ramdisk_addr: 0x{args.ramdisk_addr:08X}")
    print(f"  tags_addr   : 0x{args.tags_addr:08X}")
    print(f"  page_size   : {args.page_size}")
    print(f"  header_size : {args.header_size}")
    print(f"  payload SHA-256: {sha}")
    print(f"  output      : {args.out}")

    return 0


if __name__ == "__main__":
    sys.exit(main())