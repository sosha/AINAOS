#!/usr/bin/env bash
# Gate: no binary blobs in git.
# Local reference material (STUFF/, reference/, blu-xl/ submodule) is ignored.
set -eu
cd "$(dirname "$0")/.."

if git rev-parse --show-toplevel >/dev/null 2>&1; then
    tracked=$(git ls-files)
elif command -v git.exe >/dev/null 2>&1 && command -v wslpath >/dev/null 2>&1; then
    # Windows worktrees store a Windows path in their .git pointer file. Linux
    # Git under WSL misreads that as a relative path; use native Git with a
    # translated worktree path so both the Windows and WSL build paths work.
    tracked=$(git.exe -C "$(wslpath -w "$PWD")" ls-files | tr -d '\r')
else
    echo "ERROR: cannot read tracked files from this worktree (gitdir path unsupported)" >&2
    exit 2
fi

bad=$(printf '%s\n' "$tracked" | grep -Ei '\.(bin|img|so|apk|zip|ko|elf|dtb|jar|o|a)$' || true)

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
