#!/usr/bin/env python3
"""Report remaining legacy third-party UI brand references outside docs/archive/.

Tracks occurrences of 'Lumen', 'Metro', 'Slab-Metro', 'WP7', and 'AINA LLM' in
active code, docs, and tests so the beta rebrand (#361) can ratchet down to 0.

Usage:
    python3 tools/check_beta_branding.py [--warn-only]
"""

from __future__ import annotations

import argparse
import re
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TERMS = ("Lumen", "Metro", "Slab-Metro", "WP7", "AINA LLM")
SKIP_PREFIXES = (
    "docs/archive/",
    "docs/evidence/",
    "docs/decisions/",
    "docs/beta-strategy.md",
    "docs/beta-refactor-plan.md",
    "tools/check_beta_branding.py",
)
EXTS = {".S", ".s", ".md", ".sh", ".py"}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--warn-only", action="store_true")
    args = ap.parse_args()

    counts: Counter[str] = Counter()
    for p in sorted(ROOT.rglob("*")):
        if not p.is_file() or p.suffix not in EXTS:
            continue
        rel = p.relative_to(ROOT).as_posix()
        if rel.startswith((".git/", "build/", "STUFF/", "reference/", "backups/")):
            continue
        if any(rel.startswith(pref) for pref in SKIP_PREFIXES):
            continue
        text = p.read_text(encoding="utf-8", errors="ignore")
        for term in TERMS:
            n = text.count(term)
            if n:
                counts[term] += n

    total = sum(counts.values())
    print("check_beta_branding: remaining legacy UI references (active files)")
    for term in TERMS:
        print(f"  {term:11}: {counts[term]}")
    print(f"check_beta_branding: total={total}")
    if total and not args.warn_only:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
