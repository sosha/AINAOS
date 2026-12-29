#!/usr/bin/env python3
"""Report cross-layer `bl` call dependencies across AINAOS source directories.

Prints a deterministic edge count matrix and flags edges outside the target
downward-only modular architecture. Pass --warn-only during the incremental
beta refactor; Phase 8 promotes this to a hard CI failure.

Usage:
    python3 tools/check_deps.py [--warn-only]
"""

from __future__ import annotations

import argparse
import re
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DIRS = ("include", "lib", "platform", "drivers", "hal", "kernel", "fs", "gui", "user", "boot")

GLOBAL_RE = re.compile(r"^\s*\.global\s+([A-Za-z0-9_]+)")
BL_RE = re.compile(r"^\s*bl\s+([A-Za-z0-9_]+)")

# Target downward-only allowed cross-layer edges.
ALLOWED_EDGES = {
    ("platform", "drivers"),
    ("platform", "lib"),
    ("drivers", "lib"),
    ("fs", "drivers"),
    ("fs", "lib"),
    ("kernel", "platform"),
    ("kernel", "drivers"),
    ("kernel", "fs"),
    ("kernel", "lib"),
    ("gui", "lib"),
    ("gui", "kernel"),  # temporary until pure client/IPC boundary completes
    ("user", "lib"),
    ("boot", "kernel"),
    ("boot", "platform"),
}


def scan() -> tuple[Counter[tuple[str, str]], dict[str, str]]:
    defs: dict[str, str] = {}
    files: list[tuple[str, Path]] = []
    for d in DIRS:
        base = ROOT / d
        if not base.exists():
            continue
        for p in sorted(base.rglob("*")):
            if p.is_file() and p.suffix in (".S", ".s"):
                files.append((d, p))
                text = p.read_text(encoding="utf-8", errors="ignore")
                for line in text.splitlines():
                    m = GLOBAL_RE.match(line)
                    if m:
                        defs[m.group(1)] = d

    edges: Counter[tuple[str, str]] = Counter()
    for src_dir, p in files:
        text = p.read_text(encoding="utf-8", errors="ignore")
        for line in text.splitlines():
            m = BL_RE.match(line)
            if not m:
                continue
            sym = m.group(1)
            dst_dir = defs.get(sym)
            if dst_dir and dst_dir != src_dir:
                edges[(src_dir, dst_dir)] += 1
    return edges, defs


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--warn-only", action="store_true")
    ap.add_argument("--max-types", type=int, default=None,
                    help="Ratchet cap: fail if disallowed edge types exceed this value.")
    ap.add_argument("--max-edges", type=int, default=None,
                    help="Ratchet cap: fail if total disallowed bl edge count exceeds this value.")
    args = ap.parse_args()

    edges, _ = scan()
    violations = []
    print("check_deps: cross-layer bl edges (src -> dst: count)")
    for (src, dst), count in sorted(edges.items()):
        ok = (src, dst) in ALLOWED_EDGES
        tag = "OK" if ok else "VIOLATION"
        print(f"  [{tag:9}] {src:9} -> {dst:9} : {count}")
        if not ok:
            violations.append((src, dst, count))

    total_edges = sum(c for _, _, c in violations)
    print(f"check_deps: {len(violations)} disallowed edge type(s) ({total_edges} total edge(s)) remaining.")

    failed = False
    if args.max_types is not None and len(violations) > args.max_types:
        print(f"ERROR: disallowed edge types {len(violations)} > ratchet cap {args.max_types}")
        failed = True
    if args.max_edges is not None and total_edges > args.max_edges:
        print(f"ERROR: disallowed edge count {total_edges} > ratchet cap {args.max_edges}")
        failed = True
    if failed:
        return 1
    if violations and not args.warn_only and args.max_types is None and args.max_edges is None:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
