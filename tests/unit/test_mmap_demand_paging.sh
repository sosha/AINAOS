#!/bin/bash
# Issue #178 lazy anonymous mmap acceptance test.
# The EL0 self-test calls SYS_MMAP, touches two unmapped pages, and verifies
# that their values survive independent page-fault/retry paths.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_mmap_demand_paging =="
if ! bash "$here/test_el0.sh"; then
    echo "RESULT: FAIL (EL0 lazy mmap path)"
    exit 1
fi
echo "RESULT: PASS (two-page lazy mmap survived swap-out and swap-in)"
