#!/usr/bin/env bash
# Standalone QEMU test for MT6795 RTC BBPU power-off fallback (#371)
# and runtime diag-gated debug CLI dispatcher (#354).
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_phase19.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase19.S \
    drivers/power/mtk_rtc_bbpu.S \
    kernel/shell_debug/cli.S \
    kernel/diag.S

LOG=build/test_phase19.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE19_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
