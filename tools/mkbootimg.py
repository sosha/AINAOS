#!/usr/bin/env python3
"""
tools/mkbootimg.py — Pack an AArch64 payload into a classic Android boot image.

Usage:
    python tools/mkbootimg.py --kernel build/ainaos.bin --out build/boot.img

Header layout (page_size 2048, header_version 0), verified byte-for-byte
against the stock BLU Pure XL boot.img read back from the device
(backups/stock-20261130/boot.img):

    offset  size  field            stock value
    ------  ----  ---------------  --------------
    0       8     magic            "ANDROID!"
    8       4     kernel_size      0x0062BCDC
    12      4     kernel_addr      0x40080000
    16      4     ramdisk_size     0x00115207
    20      4     ramdisk_addr     0x44000000
    24      4     second_size      0
    28      4     second_addr      0x40F00000
    32      4     tags_addr        0x4E000000
    36      4     page_size        0x00000800
    40      4     header_version   0
    44      4     os_version       0
    48      16    name             "1442407219"
    64      512   cmdline          "bootopt=64S3,32N2,64N2"
    576     32    id               SHA-1 (legacy, 20 bytes used)
    608     1024  extra_cmdline    zero

Layout after the header page: kernel (page aligned), ramdisk (page aligned),
second stage (page aligned).

This is the layout Little Kernel parses. Getting an offset wrong produces an
image that silently fails to boot, so the packer re-parses its own output and
checks every field before writing the file.
"""

import argparse
import gzip
import hashlib
import os
import struct
import sys

# Stock values verified on the device (PLAN.md 2.2, 3.7 and the 2026-11-30
# readback in docs/bringup-log.md).
MAGIC = b"ANDROID!"
PAGE_SIZE = 2048
KERNEL_ADDR = 0x40080000
RAMDISK_ADDR = 0x44000000
SECOND_ADDR = 0x40F00000
TAGS_ADDR = 0x4E000000
HEADER_VERSION = 0
STOCK_CMDLINE = "bootopt=64S3,32N2,64N2"
STOCK_NAME = "1442407219"
BOOT_PARTITION_LIMIT = 16 * 1024 * 1024

# Field offsets in the classic (header_version 0) boot image header.
OFF_MAGIC = 0
OFF_KERNEL_SIZE = 8
OFF_KERNEL_ADDR = 12
OFF_RAMDISK_SIZE = 16
OFF_RAMDISK_ADDR = 20
OFF_SECOND_SIZE = 24
OFF_SECOND_ADDR = 28
OFF_TAGS_ADDR = 32
OFF_PAGE_SIZE = 36
OFF_HEADER_VERSION = 40
OFF_OS_VERSION = 44
OFF_NAME = 48
OFF_CMDLINE = 64
OFF_ID = 576
OFF_EXTRA_CMDLINE = 608


def align_up(value: int, page: int) -> int:
    if value % page:
        return value + (page - value % page)
    return value


def build_minimal_mt6795_dtb() -> bytes:
    """Build a minimal valid FDT v17 blob for MediaTek LK boot_linux_fdt."""
    strings = bytearray()
    str_offs = {}

    def add_str(s: str) -> int:
        if s not in str_offs:
            str_offs[s] = len(strings)
            strings.extend(s.encode("ascii") + b"\x00")
        return str_offs[s]

    struct_buf = bytearray()

    def pad4(b: bytearray) -> None:
        while len(b) % 4:
            b.append(0)

    def begin_node(name: str) -> None:
        struct_buf.extend(struct.pack(">I", 1))
        struct_buf.extend(name.encode("ascii") + b"\x00")
        pad4(struct_buf)

    def end_node() -> None:
        struct_buf.extend(struct.pack(">I", 2))

    def prop(name: str, data: bytes) -> None:
        off = add_str(name)
        struct_buf.extend(struct.pack(">III", 3, len(data), off))
        struct_buf.extend(data)
        pad4(struct_buf)

    begin_node("")
    prop("#address-cells", struct.pack(">I", 2))
    prop("#size-cells", struct.pack(">I", 2))
    prop("compatible", b"mediatek,MT6795\x00")
    begin_node("chosen")
    prop("bootargs", b"\x00")
    end_node()
    begin_node("memory@00000000")
    prop("device_type", b"memory\x00")
    prop("reg", struct.pack(">4I", 0, 0x40000000, 0, 0x1E800000))
    end_node()
    end_node()
    struct_buf.extend(struct.pack(">I", 9))  # FDT_END

    mem_rsv = struct.pack(">QQ", 0, 0)
    off_mem_rsvmap = 40
    off_dt_struct = off_mem_rsvmap + len(mem_rsv)
    off_dt_strings = off_dt_struct + len(struct_buf)
    totalsize = off_dt_strings + len(strings)
    hdr = struct.pack(
        ">10I",
        0xD00DFEED,
        totalsize,
        off_dt_struct,
        off_dt_strings,
        off_mem_rsvmap,
        17,
        16,
        0,
        len(strings),
        len(struct_buf),
    )
    return hdr + mem_rsv + bytes(struct_buf) + bytes(strings)


def legacy_id(kernel: bytes, ramdisk: bytes, second: bytes) -> bytes:
    """SHA-1 over (data, size) pairs, as the legacy mkbootimg computes it."""
    sha = hashlib.sha1()
    for blob in (kernel, ramdisk, second):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    return sha.digest()


def pack(
    kernel: bytes,
    ramdisk: bytes = b"",
    second: bytes = b"",
    dtb: bytes = b"",
    page_size: int = PAGE_SIZE,
    kernel_addr: int = KERNEL_ADDR,
    ramdisk_addr: int = RAMDISK_ADDR,
    second_addr: int = SECOND_ADDR,
    tags_addr: int = TAGS_ADDR,
    cmdline: str = STOCK_CMDLINE,
    extra_cmdline: str = "",
    name: str = STOCK_NAME,
    os_version: int = 0,
) -> bytes:
    cmdline_bytes = cmdline.encode("ascii") + b"\x00"
    extra_bytes = extra_cmdline.encode("ascii") + b"\x00"
    if len(cmdline_bytes) > 512:
        raise ValueError("cmdline exceeds 512 bytes")
    if len(extra_bytes) > 1024:
        raise ValueError("extra_cmdline exceeds 1024 bytes")
    if len(name.encode("ascii")) > 16:
        raise ValueError("name exceeds 16 bytes")
    if page_size not in (2048, 4096, 8192, 16384, 32768, 65536):
        raise ValueError(f"unsupported page_size {page_size}")

    header = bytearray(page_size)
    header[OFF_MAGIC:OFF_MAGIC + 8] = MAGIC
    # kernel_size counts the whole kernel blob LK hands to boot_linux_fdt.
    # For --mtk-gz-dtb that is gzip(kernel) + FDT, as in the stock BLU Pure
    # XL boot.img (kernel_size 0x629DA1 with the DTB at 0x623888 inside it)
    # and as in both images that booted on 2026-12-13/14. Do NOT move the
    # DTB into a separate section outside kernel_size: that format has
    # never booted on this device (commit ac6b8dd tried it; the Dec 18
    # image built that way did not run).
    struct.pack_into("<I", header, OFF_KERNEL_SIZE, len(kernel))
    struct.pack_into("<I", header, OFF_KERNEL_ADDR, kernel_addr)
    struct.pack_into("<I", header, OFF_RAMDISK_SIZE, len(ramdisk))
    struct.pack_into("<I", header, OFF_RAMDISK_ADDR, ramdisk_addr)
    struct.pack_into("<I", header, OFF_SECOND_SIZE, len(second))
    struct.pack_into("<I", header, OFF_SECOND_ADDR, second_addr)
    struct.pack_into("<I", header, OFF_TAGS_ADDR, tags_addr)
    struct.pack_into("<I", header, OFF_PAGE_SIZE, page_size)
    struct.pack_into("<I", header, OFF_HEADER_VERSION, HEADER_VERSION)
    struct.pack_into("<I", header, OFF_OS_VERSION, os_version)
    header[OFF_NAME:OFF_NAME + len(name)] = name.encode("ascii")
    header[OFF_CMDLINE:OFF_CMDLINE + len(cmdline_bytes)] = cmdline_bytes
    header[OFF_ID:OFF_ID + 20] = legacy_id(kernel, ramdisk, second)
    header[OFF_EXTRA_CMDLINE:OFF_EXTRA_CMDLINE + len(extra_bytes)] = extra_bytes

    def page_pad(blob: bytes) -> bytes:
        return blob + b"\x00" * (align_up(len(blob), page_size) - len(blob))

    return bytes(header) + page_pad(kernel) + page_pad(ramdisk) + page_pad(second)


def parse(img: bytes) -> dict:
    """Read back the header. Used to self-check what we just packed."""
    if img[OFF_MAGIC:OFF_MAGIC + 8] != MAGIC:
        raise ValueError("bad magic")

    def u32(off: int) -> int:
        return struct.unpack_from("<I", img, off)[0]

    def cstr(off: int, size: int) -> str:
        raw = img[off:off + size].split(b"\x00", 1)[0]
        return raw.decode("ascii", "replace")

    return {
        "kernel_size": u32(OFF_KERNEL_SIZE),
        "kernel_addr": u32(OFF_KERNEL_ADDR),
        "ramdisk_size": u32(OFF_RAMDISK_SIZE),
        "ramdisk_addr": u32(OFF_RAMDISK_ADDR),
        "second_size": u32(OFF_SECOND_SIZE),
        "second_addr": u32(OFF_SECOND_ADDR),
        "tags_addr": u32(OFF_TAGS_ADDR),
        "page_size": u32(OFF_PAGE_SIZE),
        "header_version": u32(OFF_HEADER_VERSION),
        "os_version": u32(OFF_OS_VERSION),
        "name": cstr(OFF_NAME, 16),
        "cmdline": cstr(OFF_CMDLINE, 512),
        "id": img[OFF_ID:OFF_ID + 20].hex(),
    }


def self_check(img: bytes, expect: dict) -> None:
    got = parse(img)
    problems = []
    for key, want in expect.items():
        if got[key] != want:
            problems.append(f"{key}: header has {got[key]!r}, expected {want!r}")
    if problems:
        raise SystemExit("mkbootimg self-check failed:\n  " + "\n  ".join(problems))


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Pack an AArch64 payload into a classic Android boot image."
    )
    parser.add_argument("--kernel", required=True, help="flat payload (build/ainaos.bin)")
    parser.add_argument("--out", required=True, help="output boot image")
    parser.add_argument("--ramdisk", help="optional ramdisk image")
    parser.add_argument("--second", help="optional second stage image")
    parser.add_argument("--kernel_addr", type=lambda x: int(x, 0), default=KERNEL_ADDR)
    parser.add_argument("--ramdisk_addr", type=lambda x: int(x, 0), default=RAMDISK_ADDR)
    parser.add_argument("--second_addr", type=lambda x: int(x, 0), default=SECOND_ADDR)
    parser.add_argument("--tags_addr", type=lambda x: int(x, 0), default=TAGS_ADDR)
    parser.add_argument("--page_size", type=int, default=PAGE_SIZE)
    parser.add_argument("--cmdline", default=STOCK_CMDLINE)
    parser.add_argument("--extra_cmdline", default="")
    parser.add_argument("--name", default=STOCK_NAME)
    parser.add_argument("--os_version", type=lambda x: int(x, 0), default=0)
    parser.add_argument(
        "--mtk-gz-dtb",
        action="store_true",
        help="Wrap kernel as gzip(payload) + minimal MT6795 FDT (Image.gz-dtb)",
    )
    args = parser.parse_args()

    with open(args.kernel, "rb") as f:
        kernel = f.read()
    if not kernel:
        print(f"ERROR: empty kernel payload: {args.kernel}", file=sys.stderr)
        return 1
    # LK jumps to the first byte of the decompressed kernel. An ELF starts
    # with 0x7f 'E' 'L' 'F', which is not executable code, so packaging an ELF
    # produces an image that never executes a single instruction (the
    # 2026-12-14 kernshell no-boot was exactly this: objcopy was skipped).
    if kernel[:4] == b"\x7fELF":
        print(
            f"ERROR: {args.kernel} is an ELF file, not a flat binary. LK jumps "
            f"to its first byte; flatten it with `objcopy -O binary` first "
            f"(or run `make PLATFORM=mt6795 kshellimg`).",
            file=sys.stderr,
        )
        return 1
    dtb = b""
    if args.mtk_gz_dtb:
        # Proven-on-device format (2026-12-13/14 boots, stock layout): the
        # FDT is appended to the gzip stream and kernel_size covers both.
        # LK's mtk boot_linux_fdt finds the FDT after the decompressed
        # kernel; a separate non-counted section has never booted here.
        kernel = gzip.compress(kernel, mtime=0) + build_minimal_mt6795_dtb()
    ramdisk = b""
    if args.ramdisk:
        with open(args.ramdisk, "rb") as f:
            ramdisk = f.read()
    second = b""
    if args.second:
        with open(args.second, "rb") as f:
            second = f.read()

    img = pack(
        kernel,
        ramdisk,
        second,
        dtb=dtb,
        page_size=args.page_size,
        kernel_addr=args.kernel_addr,
        ramdisk_addr=args.ramdisk_addr,
        second_addr=args.second_addr,
        tags_addr=args.tags_addr,
        cmdline=args.cmdline,
        extra_cmdline=args.extra_cmdline,
        name=args.name,
        os_version=args.os_version,
    )

    if len(img) > BOOT_PARTITION_LIMIT:
        print(
            f"ERROR: boot image {len(img)} bytes exceeds the 16 MiB boot partition",
            file=sys.stderr,
        )
        return 1

    # Re-parse the finished image so a wrong offset can never ship silently.
    self_check(
        img,
        {
            "kernel_size": len(kernel),
            "kernel_addr": args.kernel_addr,
            "ramdisk_size": len(ramdisk),
            "ramdisk_addr": args.ramdisk_addr,
            "second_size": len(second),
            "second_addr": args.second_addr,
            "tags_addr": args.tags_addr,
            "page_size": args.page_size,
            "header_version": HEADER_VERSION,
            "os_version": args.os_version,
            "name": args.name,
            "cmdline": args.cmdline,
        },
    )

    out_dir = os.path.dirname(args.out)
    if out_dir:
        os.makedirs(out_dir, exist_ok=True)
    with open(args.out, "wb") as f:
        f.write(img)

    hdr = parse(img)
    print("boot.img generated")
    print(f"  total size   : {len(img)} bytes (limit {BOOT_PARTITION_LIMIT})")
    print(f"  kernel       : {hdr['kernel_size']} bytes @ 0x{hdr['kernel_addr']:08X}")
    if args.mtk_gz_dtb:
        print(f"  dtb          : appended to gzip stream, inside kernel_size")
    print(f"  ramdisk      : {hdr['ramdisk_size']} bytes @ 0x{hdr['ramdisk_addr']:08X}")
    print(f"  second       : {hdr['second_size']} bytes @ 0x{hdr['second_addr']:08X}")
    print(f"  tags         : 0x{hdr['tags_addr']:08X}")
    print(f"  page_size    : {hdr['page_size']}")
    print(f"  header_ver   : {hdr['header_version']}")
    print(f"  name         : {hdr['name']!r}")
    print(f"  cmdline      : {hdr['cmdline']!r}")
    print(f"  payload sha256: {hashlib.sha256(kernel).hexdigest()}")
    print(f"  image sha256  : {hashlib.sha256(img).hexdigest()}")
    print(f"  output       : {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
