#!/usr/bin/env bash
# Enforce the size budgets. Missing artifacts are skipped, not failed.
set -eu
cd "$(dirname "$0")/.."

fail=0

target="${1:-build/ainaos.bin}"

check() {
    file=$1
    limit=$2
    label=$3

    if [ ! -f "$file" ]; then
        echo "$label: not built (skipped)"
        return 0
    fi

    size=$(stat -c%s "$file")
    printf '%-24s %10s bytes  limit %10s  ' "$label" "$size" "$limit"
    if [ "$size" -gt "$limit" ]; then
        echo "FAIL"
        fail=1
    else
        echo "OK"
    fi
}

check build/stage1.bin 1048576  "stage 1"
check "$target" 8388608  "full payload"
check build/boot.img   16777216 "boot.img (partition)"

if [ "$fail" -ne 0 ]; then
    echo "check-size: FAIL"
    exit 1
fi

echo "check-size: OK"
