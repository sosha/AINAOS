#!/usr/bin/env python3
"""Count platform/board #ifdef leaks outside platform/.

Tracks occurrences of PLATFORM_MT6795, UART_QEMU, and UART_MT6795 in runtime
source directories so the beta refactor can ratchet leaks down to zero.

Usage:
    python3 tools/check_no_platform_leaks.py [--warn-only]
"""

from __future__ import annotations

import argparse
import re
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DIRS = ("boot", "kernel", "hal", "drivers", "fs", "gui", "user", "lib")
LEAK_RE = re.compile(r"\b(PLATFORM_MT6795|UART_QEMU|UART_MT6795)\b")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--warn-only", action="store_true")
    ap.add_argument("--max-hits", type=int, default=None,
                    help="Ratchet cap: fail if total platform leak hits exceed this value.")
    args = ap.parse_args()

    counts: Counter[str] = Counter()
    total = 0
    for d in DIRS:
        base = ROOT / d
        if not base.exists():
            continue
        for p in base.rglob("*"):
            if p.is_file() and p.suffix in (".S", ".s"):
                text = p.read_text(encoding="utf-8", errors="ignore")
                hits = len(LEAK_RE.findall(text))
                if hits:
                    counts[d] += hits
                    total += hits

    print("check_no_platform_leaks: hits outside platform/")
    for d, n in sorted(counts.items()):
        print(f"  {d:9}: {n}")
    print(f"check_no_platform_leaks: total={total}")
    if args.max_hits is not None:
        if total > args.max_hits:
            print(f"ERROR: platform leaks {total} > ratchet cap {args.max_hits}")
            return 1
        return 0
    if total and not args.warn_only:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
