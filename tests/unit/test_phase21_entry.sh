#!/usr/bin/env bash
# Standalone QEMU test for clean zero-#ifdef boot/entry.S -> kernel_boot_main() (#351).
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_phase21_entry.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_entry.S \
    boot/entry.S \
    kernel/boot_main.S \
    kernel/power.S \
    kernel/diag.S \
    kernel/input/input_core.S \
    lib/ring.S \
    gui/core/screen_mgr.S \
    platform/qemu/board.S \
    drivers/power/psci.S

LOG=build/test_phase21_entry.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "ENTRY_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
