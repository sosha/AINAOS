#!/usr/bin/env python3
"""Check that 4-byte and 8-byte .bss/.data symbols in an ELF are naturally aligned.

Hardware MT6795 boots with LK leaving SCTLR_EL1.A enabled, so a 2-mod-4 global
that passes silently on QEMU hangs the device before expdb_init. This gate
inspects ELF symbols via aarch64-linux-gnu-nm (or nm) and fails if any known
4/8-byte data symbol is misaligned.

Usage:
    python3 tools/check_bss_align.py build/ainaos.qemu.elf [--strict]
    python3 tools/check_bss_align.py --self-test
"""

from __future__ import annotations

import argparse
import shutil
import subprocess
import sys

# Suffixes/prefixes whose natural alignment is >= 4 bytes (unless byte buffers).
EXEMPT_SUBSTRS = (
    "buf", "str", "msg", "txt", "name", "label", "bytes", "blob", "data",
    "pad", "tbl", "table", "ascii", "line", "prompt", "reply", "gen", "path",
    "font", "kb_row", "arg_", "symtab",
)


def find_nm() -> str:
    for cand in ("aarch64-linux-gnu-nm", "nm"):
        path = shutil.which(cand)
        if path:
            return path
    raise SystemExit("check_bss_align: no nm binary found")


def check_symbols(lines: list[str]) -> list[tuple[int, str, str, int]]:
    """Return list of (addr, sym_type, name, size) misaligned symbols."""
    bad: list[tuple[int, str, str, int]] = []
    for line in lines:
        parts = line.strip().split()
        if len(parts) < 4:
            continue
        addr_s, size_s, sym_t, name = parts[0], parts[1], parts[2], parts[3]
        if sym_t not in ("b", "B", "d", "D", "r", "R"):
            continue
        if sym_t in ("r", "R") and name.startswith(".L"):
            continue
        try:
            addr = int(addr_s, 16)
            size = int(size_s, 16)
        except ValueError:
            continue
        if size not in (4, 8):
            continue
        if sym_t in ("r", "R") and any(k in name.lower() for k in EXEMPT_SUBSTRS):
            continue
        if addr % size != 0:
            bad.append((addr, sym_t, name, size))
    return bad


def self_test() -> int:
    sample = [
        "00000000400aba5e 0000000000000004 B g_con_row_col",
        "00000000400aba60 0000000000000008 B g_ok_ptr",
        "00000000400aba61 0000000000000004 b g_bad_word",
    ]
    bad = check_symbols(sample)
    if len(bad) != 2:
        print(f"check_bss_align self-test FAIL: expected 2 bad, got {len(bad)}: {bad}")
        return 1
    print("check_bss_align self-test: OK")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("elf", nargs="?", help="Path to ELF binary")
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--warn-only", action="store_true")
    args = ap.parse_args()

    if args.self_test:
        return self_test()
    if not args.elf:
        ap.error("elf path required (or pass --self-test)")

    nm = find_nm()
    out = subprocess.run(
        [nm, "-S", "--size-sort", args.elf],
        check=True,
        stdout=subprocess.PIPE,
        text=True,
    ).stdout
    bad = check_symbols(out.splitlines())
    if not bad:
        print(f"check_bss_align: OK ({args.elf})")
        return 0
    print(f"check_bss_align: {len(bad)} misaligned symbol(s) in {args.elf}:")
    for addr, sym_t, name, size in bad[:40]:
        print(f"  0x{addr:08x} size={size} type={sym_t} {name}")
    return 0 if args.warn_only else 1


if __name__ == "__main__":
    raise SystemExit(main())
