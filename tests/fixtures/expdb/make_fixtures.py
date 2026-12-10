#!/usr/bin/env python3
"""Generate deterministic host fixtures for tools/expdb_decode.py.

Usage: make_fixtures.py OUTDIR

The fixtures are small, synthetic 512-byte records. They are generated
(not committed as binaries) so the repository stays blob-free and the
expected bytes are reviewable in this file.

Files written to OUTDIR:

  clean.bin                  3 valid records, seq 1..3
  corrupt.bin                seq 1 valid; seq 2 bad version; seq 3
                             msg_len out of range; seq 4 bad CRC;
                             seq 5 comp_len out of range
  truncated_zero.bin         1 valid record + 100 zero bytes
  truncated_erased.bin       1 valid record + 100 0xFF bytes
  truncated_magic.bin        1 valid record + a 64-byte tail that starts
                             with the AXL1 magic (torn record)
  truncated_partial_magic.bin 1 valid record + the 2-byte prefix "AX"
  mixed.bin                  seq 10, seq 12, duplicate seq 12, one
                             non-record block (gap 11 + duplicate 12)

Keep this file in sync with the fixture assertions in
tests/unit/test_expdb.sh.
"""

import os
import struct
import sys
import zlib

MAGIC = 0x314C5841  # "AXL1"


def record(
    seq,
    ts_ns,
    level,
    comp,
    msg,
    *,
    version=1,
    msg_len=None,
    comp_len=None,
    crc_delta=0,
):
    buf = bytearray(512)
    struct.pack_into("<IIQ", buf, 0, MAGIC, seq, ts_ns)
    struct.pack_into(
        "<IHH",
        buf,
        0x10,
        level,
        len(msg) if msg_len is None else msg_len,
        len(comp) if comp_len is None else comp_len,
    )
    struct.pack_into("<I", buf, 0x1C, version)
    buf[0x20 : 0x20 + min(len(comp), 32)] = comp[:32]
    buf[0x40 : 0x40 + min(len(msg), 448)] = msg[:448]
    crc = (zlib.crc32(bytes(buf)) + crc_delta) & 0xFFFFFFFF
    struct.pack_into("<I", buf, 0x18, crc)
    return bytes(buf)


def write(outdir, name, data):
    path = os.path.join(outdir, name)
    with open(path, "wb") as fh:
        fh.write(data)
    print("  %-28s %6d bytes" % (name, len(data)))


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 1:
        print("usage: make_fixtures.py OUTDIR", file=sys.stderr)
        return 2
    outdir = argv[0]
    if not outdir.strip():
        print("usage: make_fixtures.py OUTDIR", file=sys.stderr)
        return 2
    os.makedirs(outdir, exist_ok=True)

    good1 = record(1, 1_000_000_000, 3, b"boot", b"boot ok")
    good2 = record(2, 2_000_000_000, 1, b"mmc", b"timeout")
    good3 = record(3, 3_000_000_000, 4, b"dbg", b"trace")
    write(outdir, "clean.bin", good1 + good2 + good3)

    corrupt = (
        good1
        + record(2, 2_000_000_000, 3, b"boot", b"bad version", version=2)
        + record(3, 3_000_000_000, 3, b"boot", b"bad msg len", msg_len=449)
        + record(4, 4_000_000_000, 1, b"mmc", b"bad crc", crc_delta=1)
        + record(5, 5_000_000_000, 3, b"boot", b"bad comp len", comp_len=33)
    )
    write(outdir, "corrupt.bin", corrupt)

    write(outdir, "truncated_zero.bin", good1 + b"\x00" * 100)
    write(outdir, "truncated_erased.bin", good1 + b"\xff" * 100)
    write(outdir, "truncated_magic.bin", good1 + struct.pack("<I", MAGIC) + b"\x00" * 60)
    write(outdir, "truncated_partial_magic.bin", good1 + b"AX")

    mixed = (
        record(10, 10_000_000_000, 3, b"boot", b"start")
        + b"\xff" * 512
        + record(12, 12_000_000_000, 2, b"sched", b"warn")
        + record(12, 12_500_000_000, 3, b"sh", b"duplicate seq")
    )
    write(outdir, "mixed.bin", mixed)
    return 0


if __name__ == "__main__":
    sys.exit(main())
