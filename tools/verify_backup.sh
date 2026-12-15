#!/bin/bash
# tools/verify_backup.sh — verify a backup dir against its manifest (#109).
#
# Recomputes size+SHA-256 for every file listed in <dir>/manifest.txt and
# compares. Pure host-side; no adb/fastboot. Exit 0 iff everything matches.
#
# Usage: tools/verify_backup.sh <backup-dir>
set -eu
export LC_ALL=C

dir="${1:-}"
[ -n "$dir" ] || { echo "usage: $0 <backup-dir>" >&2; exit 2; }
[ -f "$dir/manifest.txt" ] || { echo "verify_backup.sh: no manifest.txt in $dir" >&2; exit 1; }
command -v sha256sum >/dev/null 2>&1 || { echo "verify_backup.sh: sha256sum not found" >&2; exit 1; }

fail=0
count=0
while read -r h s f _; do
    case "$h" in ''|'#'*) continue ;; esac
    # Tolerate CRLF manifests (Windows-created backups mix CRLF/LF —
    # the 2026-11-30 MANIFEST.sha256 does); \r is not IFS whitespace,
    # so it would otherwise stick to the last field of each line.
    s="${s%$'\r'}"; f="${f%$'\r'}"
    if [ -z "${f:-}" ]; then
        # Legacy 2-field manifest ("hash  file", e.g. MANIFEST.sha256
        # from the 2026-11-30 capture): no recorded size to check.
        f="$s"; s=""
    fi
    count=$((count + 1))
    path="$dir/$f"
    if [ ! -f "$path" ]; then
        echo "MISSING   $f"; fail=1; continue
    fi
    act_s=$(wc -c < "$path" | tr -d ' ')
    act_h=$(sha256sum "$path" | cut -d' ' -f1)
    if [ -n "$s" ] && [ "$act_s" != "$s" ]; then
        echo "SIZE-DIFF $f (manifest $s, actual $act_s)"; fail=1; continue
    fi
    if [ "$act_h" != "$h" ]; then
        echo "HASH-DIFF $f"; fail=1; continue
    fi
    echo "OK        $f"
done < "$dir/manifest.txt"

[ "$count" -gt 0 ] || { echo "verify_backup.sh: manifest has no entries" >&2; exit 1; }

# Informational: backup files present but not listed in the manifest.
for extra in "$dir"/*.img "$dir"/*.tar.gz; do
    [ -f "$extra" ] || continue
    b=$(basename "$extra")
    grep -q "  $b\$" "$dir/manifest.txt" || echo "UNLISTED  $b (not in manifest)"
done

if [ "$fail" -ne 0 ]; then
    echo "verify_backup.sh: FAIL" >&2
    exit 1
fi
echo "verify_backup.sh: PASS ($count files)"
