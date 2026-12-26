#!/bin/bash
# Unit test: MMC error recovery / retry classification (#103) and the
# #29/#30 hardening: known-capacity range refusal and a 1 MiB
# multi-block write -> read round-trip through the RAM-backed fake card.
#
# Builds the fault-injection image (make mmcselfelf): the real MSDC0
# driver linked with -DMMC_SELFTEST, where mmc_reg_read/mmc_reg_write
# talk to a scripted fake register block instead of MMIO at 0x11230000
# (QEMU virt has no eMMC). mmc_fault_selftest() then drives
# mmc_read_block/mmc_write_block through CRC errors, timeouts, a
# permanent R1 card error and bad arguments, asserting attempt counts,
# retry counts and the classified return codes.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_mmc =="
fail=0

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

make --no-print-directory mmcselfelf >/dev/null

log="$tmp/mmcself.log"
timeout 90 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.mmcself.elf \
    </dev/null >"$log" 2>&1 || true 200>&-

for pat in \
    "case1 crc-retry-then-ok ok" \
    "case2 crc-exhausted ok" \
    "case3 timeout-exhausted ok" \
    "case4 r1-permanent ok" \
    "case5 multi-crc-retry ok" \
    "case6 write-crc-retry ok" \
    "case7 cmd-crc-exhausted ok" \
    "case8 bad-args-permanent ok" \
    "case9 range-refused ok" \
    "case10 1MiB-round-trip ok" \
    "MMC-SELFTEST: PASS"
do
    if grep -qF "$pat" "$log"; then
        echo "  ok: $pat"
    else
        echo "  FAIL: missing '$pat'"
        fail=1
    fi
done

if grep -qF "FAIL" "$log"; then
    echo "  FAIL: self-test reported a failure"
    cat "$log"
    fail=1
fi

# The retry/classification helpers must exist in the MT6795 image too
# (the self-test image compiles the same driver source, but the objects
# are linked separately — verify the silicon build carries them).
make --no-print-directory PLATFORM=mt6795 build >/dev/null
for poll in pio_read_poll pio_write_poll; do
    if sed -n "/^${poll}:/,/^pio_.*_xfer:/p" hal/mmc_hal.S | grep -qF "bl task_sleep"; then
        echo "  ok: $poll yields during MT6795 data stalls"
    else
        echo "  FAIL: $poll does not yield during MT6795 data stalls"
        fail=1
    fi
done
for sym in mmc_read_block_once mmc_write_block_once mmc_transfer_recover \
           mmc_error_is_transient mmc_retry_delay_us mmc_clear_status \
           g_mmc_last_error g_mmc_retry_count g_mmc_bus_width g_mmc_clock_hz; do
    if aarch64-linux-gnu-nm build/ainaos.mt6795.elf | grep -qE " $sym$"; then
        echo "  ok: mt6795 image has $sym"
    else
        echo "  FAIL: mt6795 image missing $sym"
        fail=1
    fi
done

# Legacy unclassified codes must be gone from the driver source.
for bad in 'mov x0, #-3' 'mov x0, #-10' 'mov x0, #-11' 'mov x0, #-12'; do
    if grep -qF "$bad" hal/mmc_hal.S; then
        echo "  FAIL: legacy generic error code still present: $bad"
        fail=1
    fi
done
echo "  ok: no legacy -3/-10/-11/-12 generic codes in mmc_mtk.S"

# The public wrappers must call the _once helpers, the transient test,
# recovery and udelay (backoff) — i.e. the retry loop is really wired.
# (--disassemble=<sym> because objdump splits functions at local labels.)
for fn in mmc_read_block mmc_write_block; do
    section=$(aarch64-linux-gnu-objdump -d --disassemble="$fn" build/ainaos.mt6795.elf | grep -cE "bl.*<(mmc_(read|write)_block_once|mmc_error_is_transient|mmc_transfer_recover|mmc_retry_delay_us|udelay)>" || true)
    if [ "$section" -ge 5 ]; then
        echo "  ok: $fn wrapper wires once/transient/recover/backoff ($section calls)"
    else
        echo "  FAIL: $fn wrapper missing retry wiring (found $section calls)"
        fail=1
    fi
done

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (MMC retry/backoff/classification #103)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
