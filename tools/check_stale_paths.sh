#!/usr/bin/env bash
# Check for stale paths in tracked docs (non-archive).
#
# Fails if any tracked Markdown file outside docs/archive/ references paths
# that were retired during the 2026-12 documentation consolidation:
#   research/phase0, docs/build.md, docs/toolchain.md, docs/gui-spec.md,
#   docs/toolkit.md, docs/home-screen.md, docs/llm-benchmark.md,
#   docs/virtual_memory_design.md, docs/hardware/EVIDENCE_REGISTER.md,
#   general.md, PLAN.md, blu-xl/ host paths, /mnt/d/, /mnt/c/Users/user/,
#   %USERPROFILE%\AINAOS-nvram-second-copy\
#
# Usage: bash tools/check_stale_paths.sh
# Exit 0 = clean, exit 1 = stale references found.

set -u

PATTERNS='research/phase0|docs/build\.md|docs/toolchain\.md|docs/gui-spec\.md|docs/toolkit\.md|docs/home-screen\.md|docs/llm-benchmark\.md|docs/virtual_memory_design\.md|docs/hardware/EVIDENCE_REGISTER\.md|(^|[^/])general\.md|(^|[^/])PLAN\.md|/mnt/[cd]/|%USERPROFILE%'

fail=0
while IFS= read -r file; do
  case "$file" in
    docs/archive/*) continue ;;
  esac
  if grep -nE "$PATTERNS" "$file" >/dev/null 2>&1; then
    echo "STALE PATH/TERM in $file:"
    grep -nE "$PATTERNS" "$file" | head -5
    fail=1
  fi
done < <(git ls-files '*.md')

if [[ $fail -eq 1 ]]; then
  echo "FAIL: stale path references found in active docs"
  exit 1
fi

echo "PASS: no stale path references in active docs"
exit 0