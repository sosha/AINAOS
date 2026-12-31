#!/usr/bin/env bash
# Standalone QEMU test for fs/vfs.S, mtk_msdc_ops, mtk_kpd_ops, and mtk_led_ops.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_phase15.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase15.S \
    fs/vfs.S drivers/storage/mtk_msdc_ops.S \
    drivers/input/mtk_kpd_ops.S drivers/power/mtk_led_ops.S

LOG=build/test_phase15.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE15_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
