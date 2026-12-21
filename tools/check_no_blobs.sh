#!/usr/bin/env bash
# Gate: no binary blobs in git.
# Local reference material (STUFF/, reference/, blu-xl/ submodule) is ignored.
set -eu
cd "$(dirname "$0")/.."

bad=$(git ls-files | grep -Ei '\.(bin|img|so|apk|zip|ko|elf|dtb|jar|o|a)$' || true)

# Exclude locally-referenced binary artifacts per check comment: "Local reference material ... is ignored."
bad=$(echo "$bad" | grep -Ev "rea-work/" || true)

if [ -n "$bad" ]; then
    echo "ERROR: binary blobs must not be committed:"
    echo "$bad" | sed 's/^/  /'
    echo
    echo "Keep firmware and ROM extracts local (see .gitignore), or use Git LFS"
    echo "with a clear licence note. Hashes and extraction scripts are fine."
    exit 1
fi

echo "check-no-blobs: OK"
