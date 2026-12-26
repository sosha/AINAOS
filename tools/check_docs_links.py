#!/usr/bin/env python3
"""Check relative Markdown links and image paths in tracked documentation.

Default file set: all tracked and untracked-unignored ``*.md`` files reported by
git. External URLs, mailto links and pure ``#anchor`` links are ignored. Code
blocks and inline code spans are skipped so examples do not produce false
positives.

Usage:
    python3 tools/check_docs_links.py [FILE ...]
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parent.parent

# Inline links/images: [text](target) or ![alt](target), with optional
# <...> target brackets and optional title. Targets are parsed conservatively;
# a target containing spaces must be wrapped in angle brackets or encoded.
INLINE_LINK_RE = re.compile(
    r"!?\[[^\]]*\]\(\s*(<[^>]+>|[^)\s]+)(?:\s+(?:\"[^\"]*\"|'[^']*'|\([^)]*\)))?\s*\)"
)
REFERENCE_DEF_RE = re.compile(r"^\s*\[[^\]]+\]:\s*(<[^>]+>|\S+)")
HTML_ATTR_RE = re.compile(r"""(?:href|src)\s*=\s*["']([^"']+)["']""")
INLINE_CODE_RE = re.compile(r"`+[^`]*`+")
FENCE_RE = re.compile(r"^\s*(```|~~~)")
SCHEME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9+.-]*:")


def git_markdown_files() -> list[Path]:
    """Return tracked and untracked-but-not-ignored Markdown files."""
    out = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "*.md"],
        cwd=ROOT,
        check=True,
        stdout=subprocess.PIPE,
    ).stdout
    names = sorted({p for p in out.decode("utf-8").split("\0") if p})
    return [ROOT / name for name in names]


def strip_ignored_regions(text: str) -> list[tuple[int, str]]:
    """Return (line_number, line) pairs outside fenced code blocks, with inline
    code spans removed."""
    result: list[tuple[int, str]] = []
    in_fence = False
    fence_marker = ""
    for lineno, line in enumerate(text.splitlines(), start=1):
        match = FENCE_RE.match(line)
        if match:
            marker = match.group(1)
            if not in_fence:
                in_fence = True
                fence_marker = marker
                continue
            if marker == fence_marker:
                in_fence = False
                fence_marker = ""
                continue
        if in_fence:
            continue
        result.append((lineno, INLINE_CODE_RE.sub("", line)))
    return result


def is_external(target: str) -> bool:
    if not target or target.startswith("#"):
        return True
    if target.startswith("//"):
        return True
    return bool(SCHEME_RE.match(target))


def resolve_target(markdown_file: Path, raw_target: str) -> tuple[str, Path]:
    target = raw_target.strip()
    if target.startswith("<") and target.endswith(">"):
        target = target[1:-1].strip()
    # Drop optional fragment/query before resolving the filesystem path.
    target = target.split("#", 1)[0].split("?", 1)[0]
    fully_decoded = unquote(target)
    base = markdown_file.parent
    if fully_decoded.startswith("/"):
        candidate = ROOT / fully_decoded.lstrip("/")
    else:
        candidate = base / fully_decoded
    return raw_target, candidate


def check_file(markdown_file: Path) -> list[tuple[int, str, str]]:
    text = markdown_file.read_text(encoding="utf-8", errors="replace")
    problems: list[tuple[int, str, str]] = []
    for lineno, line in strip_ignored_regions(text):
        targets: list[str] = []
        for match in INLINE_LINK_RE.finditer(line):
            targets.append(match.group(1))
        for match in HTML_ATTR_RE.finditer(line):
            targets.append(match.group(1))
        definition = REFERENCE_DEF_RE.match(line)
        if definition:
            targets.append(definition.group(1))
        for raw_target in targets:
            if is_external(raw_target):
                continue
            raw, candidate = resolve_target(markdown_file, raw_target)
            if not candidate.exists():
                # Also tolerate targets given relative to repository root.
                root_candidate = ROOT / unquote(raw.lstrip("/"))
                if root_candidate.exists():
                    continue
                try:
                    rel = markdown_file.relative_to(ROOT)
                except ValueError:
                    rel = markdown_file
                problems.append((lineno, raw, str(candidate.relative_to(ROOT) if candidate.is_relative_to(ROOT) else candidate)))
    return problems


def main(argv: list[str]) -> int:
    files = [Path(a).resolve() for a in argv[1:]] if len(argv) > 1 else git_markdown_files()
    total_links = 0
    problem_count = 0
    for path in files:
        if not path.is_file():
            print(f"warning: not a file: {path}", file=sys.stderr)
            continue
        rel = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
        problems = check_file(path)
        if problems:
            print(f"{rel}:")
            for lineno, raw, missing in problems:
                print(f"  {rel}:{lineno}: broken relative link '{raw}' (resolved: {missing})")
                problem_count += 1
    print(f"Checked {len(files)} Markdown file(s); {problem_count} broken relative link(s).")
    return 1 if problem_count else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
