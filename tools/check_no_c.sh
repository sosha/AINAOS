#!/usr/bin/env bash
# Gate: the runtime is assembly only.
set -eu
cd "$(dirname "$0")/.."

dirs="boot kernel drivers fs user platform gui lib"
bad=$(find $dirs -type f \
    \( -name '*.c' -o -name '*.h' -o -name '*.cc' -o -name '*.cpp' \) \
    -not -path './build/*' 2>/dev/null || true)

if [ -n "$bad" ]; then
    echo "ERROR: C sources are not allowed in the AINAOS runtime:"
    echo "$bad" | sed 's/^/  /'
    echo
    echo "The runtime is AArch64 assembly. Python is allowed in tools/ and tests/."
    exit 1
fi

echo "check-no-c: OK"
