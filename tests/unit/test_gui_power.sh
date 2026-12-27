#!/usr/bin/env bash
# Standalone QEMU test for āinaUI screen_mgr, input_router, stoundi_client,
# panel_s6e3ha0 DSI commands, and kernel/power.S ordered shutdown.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_gui_power.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_gui_power.S \
    gui/core/screen_mgr.S gui/core/input_router.S gui/client/stoundi_client.S \
    kernel/input/input_core.S kernel/power.S \
    drivers/display/panel_null.S drivers/display/panel_s6e3ha0.S \
    lib/ring.S lib/str.S

LOG=build/test_gui_power.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "GUI_POWER_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
