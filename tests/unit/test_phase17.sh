#!/usr/bin/env bash
# Standalone QEMU test for MT6795 DSI0 CMDQ backend + S6E3HA0 panel_ops
# and MT6795 g_board_desc 1 GiB GGUF model arena bounds (#353, #370).
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_phase17.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase17.S \
    drivers/display/mtk_dsi_cmdq.S \
    drivers/display/panel_s6e3ha0.S \
    platform/mt6795/board.S \
    drivers/input/mtk_touch_ops.S \
    drivers/input/rmi4_decode.S kernel/input/input_core.S lib/ring.S

LOG=build/test_phase17.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE17_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
