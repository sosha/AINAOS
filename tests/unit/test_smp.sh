#!/bin/bash
# Unit test: SMP secondary bring-up (#25).
#
# Builds the -DSMP_BRINGUP image and boots it three times:
#   1. virt, -smp 4              : CPUs 1-3 start via PSCI CPU_ON (HVC).
#   2. virt,secure=on, -smp 4    : same after the EL3 -> non-secure EL1 drop.
#   3. virt, 1 CPU               : every CPU_ON is refused, the kernel prints
#                                  the single-core fallback and still boots.
#
# A started secondary must install the vector table, enable the MMU with core
# 0's page tables, print its MPIDR and park. A data abort, undefined
# instruction or panic in any run fails the test.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_smp =="

make --no-print-directory PLATFORM=qemu smpelf >/dev/null

fail=0
log=$(mktemp)
trap 'rm -f "$log"' EXIT

run() {
    machine="$1"
    smp="$2"
    : >"$log"
    set +e
    if [ "$smp" -gt 1 ]; then
        timeout 6 qemu-system-aarch64 -M "$machine" -cpu cortex-a53 -smp "$smp" \
            -m 512M -nographic -nic none \
            -kernel build/ainaos.qemu.smp.elf </dev/null >"$log" 2>&1 200>&-
    else
        timeout 6 qemu-system-aarch64 -M "$machine" -cpu cortex-a53 \
            -m 512M -nographic -nic none \
            -kernel build/ainaos.qemu.smp.elf </dev/null >"$log" 2>&1 200>&-
    fi
    set -e
}

faults() {
    grep -qiE 'data abort|undefined instruction|panic|unhandled exception' "$log"
}

check_multi() {
    label="$1"

    if grep -qF "SMP: started 3 secondary core(s)" "$log"; then
        echo "  ok: $label started 3 secondaries"
    else
        echo "  FAIL: $label did not start 3 secondaries"
        fail=1
    fi

    for cpu in 1 2 3; do
        if grep -Eq "SMP: cpu $cpu online mpidr=0x" "$log"; then
            echo "  ok: $label cpu $cpu reported its MPIDR"
        else
            echo "  FAIL: $label has no online report from cpu $cpu"
            fail=1
        fi
    done

    if grep -qF "SMP: online 3" "$log"; then
        echo "  ok: $label all secondaries reached the park loop"
    else
        echo "  FAIL: $label online count is not 3"
        fail=1
    fi

    if grep -qF "AINAOS v0.1" "$log"; then
        echo "  ok: $label boot CPU reached the banner"
    else
        echo "  FAIL: $label has no boot banner"
        fail=1
    fi

    # Exactly one boot banner: secondaries must park at _start instead
    # of racing the boot path (#146).
    banners=$(grep -cF "AINAOS boot/start.S" "$log" || true)
    if [ "$banners" = "1" ]; then
        echo "  ok: $label single boot banner (secondaries parked, no race)"
    else
        echo "  FAIL: $label printed $banners boot banners (secondaries raced _start)"
        fail=1
    fi

    if faults; then
        echo "  FAIL: $label took a fault"
        fail=1
    fi
}

# --- Case 1: four CPUs, three secondaries -------------------------------
run virt 4
check_multi "virt"

# --- Case 2: same after dropping from EL3 (secure=on) -------------------
run "virt,secure=on" 4
check_multi "virt,secure=on"

# --- Case 3: single CPU, CPU_ON must fail without breaking boot ---------
run virt 1

if grep -qF "SMP: started 0 secondary core(s)" "$log" && \
   grep -qF "SMP: no secondary cores (single-core boot)" "$log"; then
    echo "  ok: single-core fallback is graceful"
else
    echo "  FAIL: single-core fallback did not report and continue"
    fail=1
fi

if grep -qF "AINAOS v0.1" "$log"; then
    echo "  ok: single-core boot still reaches the banner"
else
    echo "  FAIL: single-core boot did not reach the banner"
    fail=1
fi

if faults; then
    echo "  FAIL: single-core boot took a fault"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "--- last serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (PSCI CPU_ON, secondary MPIDR reports, secure and single-core fallback)"
