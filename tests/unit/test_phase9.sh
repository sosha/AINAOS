#!/usr/bin/env bash
# Standalone QEMU test for keyboard widget, slider widget, clipped fb_draw, and mtk_uart.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_phase9.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase9.S \
    gui/widgets/keyboard.S gui/widgets/slider.S gui/core/fb_draw.S \
    drivers/uart/mtk_uart.S lib/math.S

LOG=build/test_phase9.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE9_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS (keyboard layouts, slider, clipped fb_draw, UART)"
