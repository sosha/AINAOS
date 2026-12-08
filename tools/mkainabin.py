#!/usr/bin/env python3
"""Build/verify a flat AINA binary (issue #52).

Format (little-endian, 32-byte header, see docs/hardware/flat-bin.md):

    offset  size  field
    0       4     magic     0x414E4941 ("AINA" in file order)
    4       4     version   1
    8       8     entry     absolute virtual address of the first instruction
    16      4     text_size code + read-only data, bytes
    20      4     data_size initialised writable data, bytes
    24      4     bss_size  zero-initialised data, bytes
    28      4     crc32     CRC-32/ISO-HDLC of the text+data payload

The payload follows the header: text_size + data_size bytes. bss is not stored;
the loader maps the process slab and zeroes bss_size bytes after the payload.

Input is a linked ELF whose linker script exports:

    __image_start, __data_start, __bss_start, __bss_end, _start

text_size = __data_start - __image_start (code, rodata and alignment padding)
data_size = __bss_start - __data_start  (initialised data and padding)
bss_size  = __bss_end   - __bss_start

Usage:
    python3 tools/mkainabin.py --elf build/flat_hello.elf --out build/flat_hello.aina
    python3 tools/mkainabin.py --verify build/flat_hello.aina
"""

import argparse
import os
import struct
import subprocess
import sys
import zlib

MAGIC = 0x414E4941
VERSION = 1
HEADER = struct.Struct("<IIQIIII")
HEADER_SIZE = HEADER.size

REQUIRED_SYMBOLS = (
    "__image_start",
    "__data_start",
    "__bss_start",
    "__bss_end",
    "_start",
)


def find_tool(candidates):
    for tool in candidates:
        try:
            subprocess.run([tool, "--version"], check=True,
                           capture_output=True, text=True)
            return tool
        except (FileNotFoundError, subprocess.CalledProcessError):
            continue
    return None


def read_symbols(elf):
    """Parse `readelf -sW` into {name: value} for defined symbols."""
    readelf = find_tool(("aarch64-linux-gnu-readelf", "readelf"))
    if readelf is None:
        raise SystemExit("mkainabin: no readelf found")
    text = subprocess.run([readelf, "-sW", elf], check=True,
                          capture_output=True, text=True).stdout
    symbols = {}
    for line in text.splitlines():
        parts = line.split()
        # Num: Value Size Type Bind Vis Ndx Name
        if len(parts) < 8:
            continue
        try:
            value = int(parts[1], 16)
        except ValueError:
            continue
        if parts[6] == "UND":
            continue
        symbols[" ".join(parts[7:])] = value
    return symbols


def extract_payload(elf, out_path, objcopy):
    subprocess.run([objcopy, "-O", "binary", elf, out_path], check=True)
    with open(out_path, "rb") as f:
        return f.read()


def build(args):
    syms = read_symbols(args.elf)
    missing = [name for name in REQUIRED_SYMBOLS if name not in syms]
    if missing:
        raise SystemExit("mkainabin: missing symbols: " + ", ".join(missing))

    base = syms["__image_start"]
    if args.entry not in syms:
        raise SystemExit(f"mkainabin: entry symbol {args.entry!r} not found")
    entry = syms[args.entry]
    data_start = syms["__data_start"]
    bss_start = syms["__bss_start"]
    bss_end = syms["__bss_end"]

    text_size = data_start - base
    data_size = bss_start - data_start
    bss_size = bss_end - bss_start

    if text_size <= 0:
        raise SystemExit("mkainabin: empty text region")
    if text_size + data_size + bss_size > args.max_image:
        raise SystemExit(
            f"mkainabin: image is {text_size + data_size + bss_size} bytes, "
            f"over the {args.max_image}-byte budget"
        )
    if not (base <= entry < base + text_size):
        raise SystemExit(
            f"mkainabin: entry 0x{entry:x} outside text "
            f"[0x{base:x}, 0x{base + text_size:x})"
        )

    objcopy = args.objcopy or find_tool(
        ("aarch64-linux-gnu-objcopy", "objcopy"))
    if objcopy is None:
        raise SystemExit("mkainabin: no objcopy found")

    payload_file = args.out + ".payload"
    payload = extract_payload(args.elf, payload_file, objcopy)
    os.unlink(payload_file)
    want = text_size + data_size
    if len(payload) > want:
        raise SystemExit(
            f"mkainabin: ELF payload is {len(payload)} bytes, larger than "
            f"text+data ({want}); unaccounted section?"
        )
    payload = payload.ljust(want, b"\0")

    crc = zlib.crc32(payload) & 0xFFFFFFFF
    header = HEADER.pack(MAGIC, VERSION, entry, text_size, data_size,
                         bss_size, crc)
    with open(args.out, "wb") as f:
        f.write(header)
        f.write(payload)

    print(f"mkainabin: {args.out}: entry=0x{entry:x} text={text_size} "
          f"data={data_size} bss={bss_size} crc=0x{crc:08x} "
          f"({HEADER_SIZE + len(payload)} bytes)")


def verify(path):
    with open(path, "rb") as f:
        blob = f.read()
    if len(blob) < HEADER_SIZE:
        raise SystemExit(f"mkainabin: {path}: short header")
    magic, version, entry, text_size, data_size, bss_size, crc = \
        HEADER.unpack_from(blob, 0)
    if magic != MAGIC:
        raise SystemExit(f"mkainabin: {path}: bad magic 0x{magic:08x}")
    if version != VERSION:
        raise SystemExit(f"mkainabin: {path}: unsupported version {version}")
    want = text_size + data_size
    if len(blob) != HEADER_SIZE + want:
        raise SystemExit(
            f"mkainabin: {path}: {len(blob)} bytes, header says "
            f"{HEADER_SIZE + want}"
        )
    have = zlib.crc32(blob[HEADER_SIZE:]) & 0xFFFFFFFF
    if have != crc:
        raise SystemExit(
            f"mkainabin: {path}: CRC mismatch (stored 0x{crc:08x}, "
            f"computed 0x{have:08x})"
        )
    print(f"mkainabin: {path}: OK entry=0x{entry:x} text={text_size} "
          f"data={data_size} bss={bss_size} crc=0x{crc:08x}")


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elf", help="linked input ELF")
    ap.add_argument("--out", help="output .aina file")
    ap.add_argument("--entry", default="_start", help="entry symbol")
    ap.add_argument("--objcopy", default=None,
                    help="objcopy binary (default: cross, then host)")
    ap.add_argument("--max-image", type=lambda s: int(s, 0), default=0x1E0000,
                    help="maximum text+data+bss bytes (default: 0x1E0000)")
    ap.add_argument("--verify", metavar="FILE",
                    help="validate an existing .aina and exit")
    args = ap.parse_args()

    if args.verify:
        verify(args.verify)
        return
    if not args.elf or not args.out:
        ap.error("--elf and --out are required unless --verify is used")
    build(args)


if __name__ == "__main__":
    sys.exit(main())
