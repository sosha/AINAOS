#!/usr/bin/env bash
# Standalone QEMU test for modular āinaUI Home + Diag + Settings screens (#360).
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_phase18.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase18.S \
    gui/core/screen_mgr.S \
    gui/screens/home.S \
    gui/screens/diag.S \
    gui/screens/settings.S \
    gui/widgets/slider.S \
    kernel/diag.S \
    kernel/power.S \
    lib/math.S

LOG=build/test_phase18.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE18_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
