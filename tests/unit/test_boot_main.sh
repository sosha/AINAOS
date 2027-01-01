#!/usr/bin/env bash
# End-to-end QEMU test booting the portable kernel_boot_main() through g_board_desc
# and all *_ops drivers (pl011, gicv2, arm_arch_timer, input_fake, panel_null, ram_block).
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
python3 tools/gen_build_stamp.py --platform qemu --diag 0 --out build/build_stamp.inc

ELF=build/test_boot_main.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_boot_main.S \
    platform/qemu/board.S \
    kernel/boot_main.S kernel/power.S kernel/diag.S kernel/input/input_core.S \
    gui/core/screen_mgr.S \
    drivers/uart/pl011.S drivers/irq/gicv2.S drivers/timer/arm_arch_timer.S \
    drivers/input/input_fake.S drivers/display/panel_null.S drivers/storage/ram_block.S \
    drivers/power/psci.S \
    lib/mem.S lib/ring.S

LOG=build/test_boot_main.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "BOOT_MAIN_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
