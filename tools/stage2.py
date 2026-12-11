#!/usr/bin/env python3
"""
tools/stage2.py — Build a stage-2 payload for the AINAOS cache-loader.

The stage-2 binary format (32-byte header + payload):

    Offset  Size  Field
    ------  ----  -------------
       0       8     magic      "AINA\x00\x00\x00\x00" (5 chars + 3 pad)
       8       4     version      1
      12       4     entry      offset from payload start where execution
                         begins (0 for boot/stage2.S: stage2_entry is the
                         first instruction; --entry-offset overrides)
      16       4     text_size  size of executable code section
      20       4     data_size  size of initialised data (zeroed)
      24       4     bss_size   size of bss (zero-initialised, not in blob)
      28       4     crc32      ISO-HDLC CRC32 over exactly
                         text[0..text_size) + data[0..data_size)
                         (file padding past that region is NOT covered;
                         matches stage2_validate_and_load in
                         boot/stage1_loader.S)

The payload immediately follows the header: text [, data [, bss]].

Usage:

    python3 tools/stage2.py [--text text.bin] [--data data.bin] \
        [--bss-size N] [--entry-offset N] [--mt6795] [--out build/stage2.bin]

If --text is omitted, boot/stage2.S is compiled and linked into the blob.
--mt6795 selects the MT6795 UART0 base in the payload (default: QEMU PL011).
"""

import zlib
import struct
import sys
import os


# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
MAGIC = b"AINA\x00\x00\x00\x00"    # 8-byte magic (5 chars + 3 zero pads)
VERSION = 1
HEADER_SIZE = 32                   # 28 payload fields + 4-byte crc32


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def crc32(data: bytes) -> int:
    return zlib.crc32(data) & 0xFFFFFFFF


def align_up(value: int, align: int = 1) -> int:
    if value % align:
        return value + (align - value % align)
    return value


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def main(argv: list[str] | None = None) -> int:
    argv = argv or sys.argv[1:]

    # defaults
    text_file: str | None = None
    data_file: str | None = None
    bss_size: int = 0
    entry_offset: int = 0            # stage2_entry is the payload's first insn
    mt6795: bool = False
    out_file: str = "build/stage2.bin"

    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--text" and i + 1 < len(argv):
            text_file = argv[i + 1]
            i += 2
        elif a == "--data" and i + 1 < len(argv):
            data_file = argv[i + 1]
            i += 2
        elif a == "--bss-size" and i + 1 < len(argv):
            bss_size = int(argv[i + 1])
            i += 2
        elif a == "--entry-offset" and i + 1 < len(argv):
            entry_offset = int(argv[i + 1], 0)
            i += 2
        elif a == "--mt6795":
            mt6795 = True
            i += 1
        elif a == "--out" and i + 1 < len(argv):
            out_file = argv[i + 1]
            i += 2
        else:
            print(f"unknown option: {a}", file=sys.stderr)
            print("usage: stage2.py [--text bin] [--data bin] [--bss-size N] "
                  "[--entry-offset N] [--mt6795] [--out bin]", file=sys.stderr)
            return 2

    # ------------------------------------------------------------------
    # Resolve text/data payloads
    # ------------------------------------------------------------------
    if text_file is None:
        text_file = "boot/stage2.S"

    payload: bytes | None = None
    text_size = 0

    if text_file.endswith(".S"):
        # Assemble the .S file using the cross-compiler
        import subprocess
        cc = os.environ.get("CC", "aarch64-linux-gnu-gcc")
        lds = os.environ.get("STAGE2_LDS", "boot/stage2.ld")
        cc_args = [cc, "-nostdlib", "-nostartfiles", "-static", "-no-pie",
                   "-Wl,--build-id=none", "-T", lds]
        if mt6795:
            cc_args.append("-DUART_MT6795")
        cc_args += ["-o", "/tmp/stage2.elf", text_file]
        p1 = subprocess.run(cc_args, capture_output=True)
        if p1.returncode != 0:
            print(p1.stderr.decode())
            return 1
        p2 = subprocess.run(["aarch64-linux-gnu-objcopy", "-O", "binary",
                            "/tmp/stage2.elf", "/tmp/stage2.bin"], capture_output=True)
        if p2.returncode != 0:
            print(p2.stderr.decode())
            return 1
        with open("/tmp/stage2.bin", "rb") as f:
            payload = f.read()
        text_size = len(payload)
    else:
        if not os.path.isfile(text_file):
            text_blob = b"\xf0\xff\xff\xef"  # endless wfi loop
            payload = text_blob
            text_size = 4
            data_size = 0
            bss_size = 0
        else:
            with open(text_file, "rb") as f:
                payload = f.read()
            text_size = len(payload)

    if payload is None:
        print("payload was not set", file=sys.stderr)
        return 1

    if data_file is not None:
        with open(data_file, "rb") as f:
            data = f.read()
        data_size = len(data)
    else:
        data = b""
        data_size = 0

    # CRC covers exactly text+data (what stage2_validate_and_load checks);
    # zero padding to a 4-byte boundary is file-only and excluded.
    crc_region = payload[:text_size] + data
    padded_payload = payload.ljust(align_up(text_size + data_size, 4), b"\x00")

    # ------------------------------------------------------------------
    # Build the 32-byte header
    # ------------------------------------------------------------------
    header = bytearray(HEADER_SIZE)
    header[0:8] = MAGIC
    struct.pack_into("<I", header, 8, VERSION)
    struct.pack_into("<I", header, 12, entry_offset)
    struct.pack_into("<I", header, 16, text_size)
    struct.pack_into("<I", header, 20, data_size)
    struct.pack_into("<I", header, 24, bss_size)
    struct.pack_into("<I", header, 28, crc32(crc_region))

    # ------------------------------------------------------------------
    # Write output: header + payload
    # ------------------------------------------------------------------
    out_path = os.path.abspath(out_file)
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(bytes(header) + padded_payload)

    # ------------------------------------------------------------------
    # Print a verification line for the bootloader
    # ------------------------------------------------------------------
    print(f"stage2: magic={MAGIC!r} version={VERSION} entry={entry_offset} "
          f"text_size={text_size} data_size={data_size} bss_size={bss_size} "
          f"crc32={crc32(crc_region):08x} out={out_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

