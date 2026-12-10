#!/usr/bin/env python3
"""Decode an AINAOS expdb persistent-log dump (#108).

Reads a raw dump of the eMMC `expdb` partition (or just the ring
region at partition offset +8 MiB) and prints the structured log
records written by kernel/expdb.S. The dump format is a ring of
fixed-size 512-byte records; scanning is alignment-based, so a
whole-partition dump works: non-record blocks (erased space, stock
MediaTek expdb contents, ...) are skipped, records with a valid
magic but a bad CRC/length/version are reported as corrupt, and
valid records are emitted sorted by sequence number with any
sequence gaps called out.

A dump may end mid-record. The trailing partial block (< 512 B) is
reported with its size and character: `zero` (sparse padding),
`erased` (all 0xFF), or `nonzero` (data, possibly a torn record).
A tail that begins with the AXL1 magic is flagged explicitly and,
like any nonzero torn tail, makes `--strict` exit 3 so a truncated
capture cannot masquerade as a clean log.

Record layout (512 bytes, little-endian) - mirror of kernel/expdb.S:
  0x00 u32 magic       "AXL1" (0x314C5841)
  0x04 u32 seq         monotonic record sequence (resumes after reboot)
  0x08 u64 timestamp_ns  timer_uptime_ns() at log time
  0x10 u32 level       0=PANIC 1=ERROR 2=WARN 3=INFO 4=DEBUG
  0x14 u16 msg_len     used bytes of the message field (<=448)
  0x16 u16 comp_len    used bytes of the component field (<=32)
  0x18 u32 crc32       CRC-32/ISO-HDLC over all 512 bytes with this
                       field zeroed (zlib.crc32 convention)
  0x1C u32 version     1
  0x20 char comp[32]   component tag, NUL padded
  0x40 char msg[448]   message bytes

Examples:
  expdb_decode.py expdb.bin                # human-readable text
  expdb_decode.py expdb.bin --json         # JSON object on stdout
  expdb_decode.py expdb.bin --json > log.json
  cat serial.log | expdb_decode.py -       # stdin (e.g. EXPDBREC hex
                                           # lines need extraction first;
                                           # see docs/hardware/expdb.md)

Exit codes: 0 = at least one valid record (and, with --strict, no
corrupt records, no sequence gaps/duplicates, and no torn tail);
1 = I/O or usage error; 2 = no valid records found; 3 = --strict
found corruption/gaps/duplicates/a torn tail.
"""

import argparse
import json
import struct
import sys
import zlib

REC_SIZE = 512
MAGIC = 0x314C5841  # "AXL1"
VERSION = 1
COMP_MAX = 32
MSG_MAX = 448
LEVEL_NAMES = {0: "PANIC", 1: "ERROR", 2: "WARN", 3: "INFO", 4: "DEBUG"}

FMT_HEAD = "<IIQ IHHII"  # magic, seq, ts_ns, level, msg_len, comp_len, crc, version
HEAD_SIZE = 32  # 4+4+8+4+2+2+4+4; comp starts at 0x20, msg at 0x40


def crc_of(chunk: bytes) -> int:
    """CRC-32/ISO-HDLC over the record with the CRC field zeroed."""
    buf = bytearray(chunk)
    buf[0x18:0x1C] = b"\x00\x00\x00\x00"
    return zlib.crc32(bytes(buf)) & 0xFFFFFFFF


def decode_text(raw: bytes) -> str:
    """Lossless-ish rendering: escape controls/quotes/backslash."""
    out = []
    for b in raw:
        if b == 0x5C:
            out.append("\\\\")
        elif b == 0x22:
            out.append('\\"')
        elif b == 0x0A:
            out.append("\\n")
        elif b == 0x0D:
            out.append("\\r")
        elif b == 0x09:
            out.append("\\t")
        elif 0x20 <= b < 0x7F:
            out.append(chr(b))
        else:
            out.append("\\x%02x" % b)
    return "".join(out)


def parse_record(chunk: bytes, offset: int):
    """Return (record_dict, None) if valid, else (None, corrupt_dict)."""
    magic, seq, ts_ns, level, msg_len, comp_len, crc, version = struct.unpack_from(
        FMT_HEAD, chunk, 0
    )
    assert magic == MAGIC  # caller already matched the magic

    def corrupt(reason: str):
        # Keep the header fields that are safe to read even when the
        # lengths/version/CRC are wrong: they make a corrupt block
        # diagnosable without guessing from raw bytes.
        return None, {
            "offset": offset,
            "reason": reason,
            "seq": seq,
            "version": version,
            "level": level,
            "msg_len": msg_len,
            "comp_len": comp_len,
            "crc32": "0x%08x" % crc,
        }

    if version != VERSION:
        return corrupt("bad version %d" % version)
    if msg_len > MSG_MAX:
        return corrupt("msg_len %d out of range" % msg_len)
    if comp_len > COMP_MAX:
        return corrupt("comp_len %d out of range" % comp_len)
    computed = crc_of(chunk)
    if computed != crc:
        return corrupt(
            "crc mismatch (stored 0x%08x computed 0x%08x)" % (crc, computed)
        )

    comp_raw = chunk[0x20 : 0x20 + comp_len]
    msg_raw = chunk[0x40 : 0x40 + msg_len]
    record = {
        "seq": seq,
        "timestamp_ns": ts_ns,
        "timestamp_ms": ts_ns // 1_000_000,
        "level": level,
        "level_name": LEVEL_NAMES.get(level, "LEVEL%d" % level),
        "component": comp_raw.decode("ascii", errors="replace"),
        "message": msg_raw.decode("ascii", errors="replace"),
        "offset": offset,
        "crc32": "0x%08x" % crc,
    }
    return record, None


def scan(data: bytes, start: int = 0):
    """Scan 512-aligned records from `start`; return (valid, corrupt, stats)."""
    valid = []
    corrupt = []
    other_blocks = 0
    scanned = 0
    off = start
    while off + REC_SIZE <= len(data):
        chunk = data[off : off + REC_SIZE]
        scanned += 1
        (magic,) = struct.unpack_from("<I", chunk, 0)
        if magic != MAGIC:
            other_blocks += 1
            off += REC_SIZE
            continue
        record, bad = parse_record(chunk, off)
        if bad is not None:
            corrupt.append(bad)
        else:
            valid.append(record)
        off += REC_SIZE

    truncated = len(data) - off  # trailing partial block (<512 B)
    tail = data[off:] if truncated else b""
    if not truncated:
        tail_state = "none"
    elif all(b == 0x00 for b in tail):
        tail_state = "zero"
    elif all(b == 0xFF for b in tail):
        tail_state = "erased"
    else:
        tail_state = "nonzero"
    # A torn record is most obvious when the magic is present but the
    # block is short. Also catch a <4-byte prefix of the magic.
    magic_le = struct.pack("<I", MAGIC)
    tail_magic = truncated >= 4 and tail[:4] == magic_le
    tail_partial_magic = 0 < truncated < 4 and tail == magic_le[:truncated]
    tail_nonzero_bytes = sum(1 for b in tail if b not in (0x00, 0xFF))

    valid.sort(key=lambda r: (r["seq"], r["offset"]))
    stats = {
        "bytes_scanned": len(data) - start if start <= len(data) else 0,
        "blocks_scanned": scanned,
        "other_blocks": other_blocks,
        "truncated_tail_bytes": truncated,
        "truncated_tail_state": tail_state,
        "truncated_tail_magic": tail_magic,
        "truncated_tail_partial_magic": tail_partial_magic,
        "truncated_tail_nonzero_bytes": tail_nonzero_bytes,
        "valid_records": len(valid),
        "corrupt_records": len(corrupt),
    }

    # Sequence gaps: seqs strictly between min and max that are absent.
    gaps = []
    duplicates = []
    if valid:
        seen = [r["seq"] for r in valid]
        stats["seq_min"] = seen[0]
        stats["seq_max"] = seen[-1]
        present = set(seen)
        counts = {}
        for s in seen:
            counts[s] = counts.get(s, 0) + 1
        duplicates = sorted(s for s, n in counts.items() if n > 1)
        missing = [s for s in range(seen[0], seen[-1] + 1) if s not in present]
        # Compress consecutive missing seqs into "a-b" ranges.
        for s in missing:
            if gaps and gaps[-1][1] == s - 1:
                gaps[-1][1] = s
            else:
                gaps.append([s, s])
    stats["gaps"] = ["%d" % a if a == b else "%d-%d" % (a, b) for a, b in gaps]
    stats["duplicate_seqs"] = duplicates
    return valid, corrupt, stats


def format_text(valid, corrupt, stats) -> str:
    lines = []
    for r in valid:
        lines.append(
            'seq=%d ts=%dms level=%s comp=%s offset=0x%x msg="%s"'
            % (
                r["seq"],
                r["timestamp_ms"],
                r["level_name"],
                decode_text(r["component"].encode("ascii", errors="replace")),
                r["offset"],
                decode_text(r["message"].encode("ascii", errors="replace")),
            )
        )
    for c in corrupt:
        lines.append(
            "CORRUPT offset=0x%x seq=%d version=%d msg_len=%d comp_len=%d "
            "reason=%s crc=%s"
            % (
                c["offset"],
                c["seq"],
                c["version"],
                c["msg_len"],
                c["comp_len"],
                c["reason"],
                c["crc32"],
            )
        )
    if stats["truncated_tail_bytes"]:
        torn = stats["truncated_tail_magic"] or stats["truncated_tail_partial_magic"]
        lines.append(
            "TRUNCATED tail=%d state=%s magic_prefix=%d nonzero_bytes=%d%s"
            % (
                stats["truncated_tail_bytes"],
                stats["truncated_tail_state"],
                1 if torn else 0,
                stats["truncated_tail_nonzero_bytes"],
                " (torn record)" if torn else "",
            )
        )
    summary = (
        "expdb_decode: valid=%(valid_records)d corrupt=%(corrupt_records)d "
        "other_blocks=%(other_blocks)d truncated_tail=%(truncated_tail_bytes)d "
        "tail_state=%(truncated_tail_state)s"
        % stats
    )
    if "seq_min" in stats:
        summary += " seq=%d..%d" % (stats["seq_min"], stats["seq_max"])
    if stats["gaps"]:
        summary += " gaps=%s" % ",".join(stats["gaps"][:16])
        if len(stats["gaps"]) > 16:
            summary += ",..."
    if stats["duplicate_seqs"]:
        summary += " duplicate_seqs=%s" % ",".join(
            str(s) for s in stats["duplicate_seqs"][:16]
        )
    lines.append(summary)
    return "\n".join(lines) + "\n"


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(
        description="Decode an AINAOS expdb persistent-log dump (#108)."
    )
    ap.add_argument(
        "file",
        help="raw expdb dump file (whole partition or ring region), or '-' for stdin",
    )
    ap.add_argument(
        "--json", action="store_true", help="emit a JSON object instead of text"
    )
    ap.add_argument(
        "--offset",
        type=lambda s: int(s, 0),
        default=0,
        help="byte offset to start scanning from (default 0; ring sits at "
        "partition offset 8388608, but auto-scan usually finds it)",
    )
    ap.add_argument(
        "--strict",
        action="store_true",
        help="exit 3 on corrupt records, sequence gaps/duplicates, or a "
        "torn (magic-prefixed / nonzero) truncated tail",
    )
    args = ap.parse_args(argv)

    try:
        if args.file == "-":
            data = sys.stdin.buffer.read()
        else:
            with open(args.file, "rb") as fh:
                data = fh.read()
    except OSError as exc:
        print("expdb_decode: cannot read %s: %s" % (args.file, exc), file=sys.stderr)
        return 1

    if args.offset < 0 or args.offset > len(data):
        print(
            "expdb_decode: --offset %d outside file (%d bytes)"
            % (args.offset, len(data)),
            file=sys.stderr,
        )
        return 1

    valid, corrupt, stats = scan(data, args.offset)

    if args.json:
        out = {
            "file": args.file,
            "summary": stats,
            "records": valid,
            "corrupt": corrupt,
        }
        sys.stdout.write(json.dumps(out, indent=2) + "\n")
    else:
        sys.stdout.write(format_text(valid, corrupt, stats))

    if not valid:
        return 2
    torn_tail = bool(
        stats["truncated_tail_magic"]
        or stats["truncated_tail_partial_magic"]
        or stats["truncated_tail_nonzero_bytes"]
    )
    if args.strict and (
        corrupt or stats["gaps"] or stats["duplicate_seqs"] or torn_tail
    ):
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())

