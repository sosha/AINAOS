#!/bin/bash
# Unit test: fault decoding, symbolised stack dump, guarded peek/poke (issue #21).
#
# Builds the payload with -DFAULT_SELFTEST and runs it under QEMU. The self-test
# (boot/start.S) decodes a table of synthetic ESRs, then does a guarded read and
# write outside the 39-bit VA (which must recover), then takes one real data
# abort from a framed function (which must dump and panic).
#
# This is a regression test for the vector wiring bug: the old table branched
# straight to fault_dispatch without saving fault_frame, so the dump was empty
# and the handler returned through a stale x30.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_fault_decode =="

make --no-print-directory faultelf >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

set +e
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.fault.elf \
    </dev/null >"$log" 2>&1 200>&-
code=$?
set -e
# 124 = timeout: expected, the payload panics into its blink loop (#18).

fail=0
check() {
    what="$1"
    if grep -qF "$what" "$log"; then
        echo "  ok: $what"
    else
        echo "  MISSING: $what"
        fail=1
    fi
}

check "FAULT-SELFTEST: decode ok"
check "data abort (same EL) write translation fault level 3"
check "data abort (same EL) read permission fault level 3"
check "alignment fault"
check "address size fault level 0"
check "access flag fault level 3"
check "instruction abort (same EL) translation fault level 3"
check "SVC (AArch64) #0x0"
check "undefined instruction"
check "FAULT-SELFTEST: peek status=0x0000000000000001"
check "FAULT-SELFTEST: poke status=0x0000000000000001"
check "FAULT-SELFTEST: guarded ok"

# The real fault: decoded, symbolised, and the dump names the faulting function.
check "STACK:"
check "pc   fault_selftest_trigger"
check "  #1  fault_selftest"
check "AINAOS PANIC"
# Coded panic (#18): the real trigger is a data abort (EC 0x25), so the
# panic must classify it as P01 before entering the blink loop.
check "code P01 data abort"

if [ "$fail" -ne 0 ]; then
    echo "--- serial log (code=$code) ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

# The nested-fault message must NOT appear in a healthy run: a clean dump never
# faults inside the reporter.
if grep -qF "nested fault while reporting" "$log"; then
    echo "  UNEXPECTED: nested fault during a clean dump"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (decode, guarded access, symbolised dump)"
exit 0
