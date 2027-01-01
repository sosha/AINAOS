#!/usr/bin/env bash
# End-to-end QEMU test for kernel/runtime.S + modular gui/screens/settings.S
# driving brightness via panel_ops and power-off via kernel/power.S.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
python3 tools/gen_build_stamp.py --platform qemu --diag 0 --out build/build_stamp.inc

ELF=build/test_phase14.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase14.S \
    platform/qemu/board.S \
    kernel/boot_main.S kernel/runtime.S kernel/diag.S kernel/power.S \
    drivers/power/psci.S \
    kernel/input/input_core kernel/sched/yield_safe.S \
    drivers/input/input_fake.S drivers/display/panel_null.S \
    gui/core/screen_mgr.S gui/core/input_router.S \
    gui/widgets/slider.S gui/screens/settings.S \
    lib/ring.S lib/math.S

LOG=build/test_phase14.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE14_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
