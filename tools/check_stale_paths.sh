#!/usr/bin/env bash
# Check for stale paths in tracked docs (active docs only).
#
# Scans tracked Markdown files, skipping historical capture trees
# (docs/archive/, docs/decisions/, docs/evidence/phase0/ and the
# raw evidence dumps under docs/evidence/). Fails if any file still
# references paths retired during the 2026-12 documentation
# consolidation, e.g.:
#   docs/build.md, docs/toolkit.md, docs/gui-spec.md,
#   docs/home-screen.md, docs/llm-benchmark.md,
#   docs/virtual_memory_design.md, docs/hardware/EVIDENCE_REGISTER.md,
#   general.md, PLAN.md, research/phase0/,
#   host paths (/mnt/d/, /mnt/c/, %USERPROFILE%).

set -u

PATTERNS='docs/build\.md|docs/toolkit\.md|docs/gui-spec\.md|docs/home-screen\.md|docs/llm-benchmark\.md|docs/virtual_memory_design\.md|docs/hardware/EVIDENCE_REGISTER\.md|(^|[^./-])general\.md|(^|[^./-])PLAN\.md|research/phase0/|/mnt/[cd]/|%USERPROFILE%'

fail=0
while IFS= read -r file; do
  case "$file" in
    docs/archive/*|docs/decisions/*|docs/evidence/phase0/*|docs/evidence/stock-runtime.md)
      continue
      ;;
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
