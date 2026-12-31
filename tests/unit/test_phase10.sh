#!/usr/bin/env bash
# Standalone QEMU test for RMI4 F12 record decoder, chat_tmpl, and card widget.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_phase10.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase10.S \
    drivers/input/rmi4_decode.S lib/llm_arch/chat_tmpl.S \
    gui/core/fb_draw.S gui/widgets/card.S lib/str.S

LOG=build/test_phase10.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE10_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
