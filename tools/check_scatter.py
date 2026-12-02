#!/usr/bin/env python3
# tools/check_scatter.py - verify an MTK scatter file against the device GPT.
#
# The scatter is a safety artifact: a wrong physical_start_addr or
# partition_size can write over another partition. This tool parses the GPT
# from a `pgpt.img` backup and compares the real partitions (name, start, size)
# with one or more scatter files.
#
# Usage:
#   tools/check_scatter.py --gpt backups/stock-20261130/pgpt.img \
#       --scatter device/blu-pure-xl/scatter.txt
#
# Optional:
#   --factory reference/firmware/MT6795_Android_scatter.txt
#       Also compare the Gionee factory scatter and report its known
#       differences (16 GB userdata size, MTK sentinel flashinfo/sgpt
#       addresses) without failing.
#
# Exit status is 0 when every real GPT partition in --scatter matches, 1
# otherwise. This needs local (gitignored) firmware blobs, so it is not part of
# `make test`/CI. See docs/hardware/scatter-comparison.md.

import argparse
import re
import struct
import sys

# Partitions that live outside the GPT: the preloader is in eMMC boot1, and
# pgpt/sgpt are the primary/backup GPT itself. MTK scatter files still list
# them, so they are expected extras.
GPT_EXTRAS = {"preloader", "pgpt", "sgpt"}

# MTK uses sentinel addresses for partitions it handles specially. They are not
# physical eMMC addresses and must not be compared with the GPT.
MTK_SENTINELS = {"flashinfo", "sgpt"}


def parse_scatter(path):
    parts = []
    current = None
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            s = line.strip()
            if s.startswith("- partition_index:"):
                current = {}
                parts.append(current)
                continue
            m = re.match(r"([a-z_]+):\s*(.*)$", s)
            if m and current is not None:
                current[m.group(1)] = m.group(2).strip()
    out = {}
    for p in parts:
        name = p.get("partition_name")
        if not name:
            continue
        out[name] = {
            "start": int(p.get("physical_start_addr", "0"), 16),
            "size": int(p.get("partition_size", "0"), 16),
            "download": p.get("is_download", "?"),
        }
    return out


def parse_gpt(path):
    data = open(path, "rb").read()
    if len(data) < 1024:
        raise SystemExit(f"{path}: too small to contain a GPT")
    hdr = data[512 : 512 + 92]
    if hdr[:8] != b"EFI PART":
        raise SystemExit(f"{path}: bad GPT signature {hdr[:8]!r}")
    entry_lba = struct.unpack_from("<Q", hdr, 72)[0]
    count = struct.unpack_from("<I", hdr, 80)[0]
    entry_size = struct.unpack_from("<I", hdr, 84)[0]
    if entry_size < 128:
        raise SystemExit(f"{path}: bad GPT entry size {entry_size}")

    out = {}
    for i in range(count):
        off = entry_lba * 512 + i * entry_size
        e = data[off : off + entry_size]
        if len(e) < 128 or e[:16] == b"\0" * 16:
            continue
        first, last = struct.unpack_from("<QQ", e, 32)
        name = e[56:128].decode("utf-16-le", errors="replace").rstrip("\0")
        out[name] = {"start": first * 512, "size": (last - first + 1) * 512}
    return out


def compare(label, gpt, scatter, allowed=frozenset()):
    problems = 0
    print(f"== {label}: {len(gpt)} GPT partitions ==")
    for name, g in gpt.items():
        if name in allowed:
            print(f"  SKIP {name}: MTK sentinel address, not physical")
            continue
        s = scatter.get(name)
        if s is None:
            print(f"  MISSING {name}: in GPT but not in scatter")
            problems += 1
        elif s["start"] != g["start"] or s["size"] != g["size"]:
            print(
                f"  DIFF {name}: GPT 0x{g['start']:X}/0x{g['size']:X} "
                f"scatter 0x{s['start']:X}/0x{s['size']:X}"
            )
            problems += 1
    for name in scatter:
        if name not in gpt and name not in GPT_EXTRAS:
            print(f"  EXTRA {name}: scatter-only, not in the GPT")
            problems += 1
    print(f"  {'OK' if problems == 0 else f'{problems} mismatch(es)'}")
    return problems


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpt", required=True, help="pgpt.img backup")
    ap.add_argument("--scatter", action="append", required=True,
                    help="scatter to verify (repeatable)")
    ap.add_argument("--factory", action="append", default=[],
                    help="factory scatter: report known differences, do not fail")
    args = ap.parse_args()

    gpt = parse_gpt(args.gpt)
    failures = 0

    for path in args.scatter:
        failures += compare(path, gpt, parse_scatter(path))

    for path in args.factory:
        # The Gionee E8 factory scatter targets a 16 GB unit: userdata is
        # 0x60000000 there instead of this device's 0xDB9F80000. Its
        # flashinfo/sgpt use MTK sentinels. Report, but do not fail.
        print()
        print(f"== factory reference: {path} ==")
        sc = parse_scatter(path)
        for name, g in gpt.items():
            s = sc.get(name)
            if s is None:
                print(f"  MISSING {name}")
                continue
            if name in MTK_SENTINELS:
                print(f"  SENTINEL {name}: 0x{s['start']:X} (MTK special)")
                continue
            if name == "userdata":
                print(
                    f"  DIFF {name}: GPT 0x{g['start']:X}/0x{g['size']:X} "
                    f"factory 0x{s['start']:X}/0x{s['size']:X} "
                    f"(expected: 16 GB factory scatter)"
                )
                continue
            if s["start"] != g["start"] or s["size"] != g["size"]:
                print(
                    f"  DIFF {name}: GPT 0x{g['start']:X}/0x{g['size']:X} "
                    f"factory 0x{s['start']:X}/0x{s['size']:X}"
                )

    if failures:
        print(f"RESULT: FAIL ({failures} mismatch(es))")
        return 1
    print("RESULT: PASS (device scatter matches the GPT)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
