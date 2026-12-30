#!/usr/bin/env bash
# Standalone QEMU test for dirty-rect tracking (#401), partial blit, and Subjects (#402).
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_gui_dirty_subjects.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_gui_dirty_subjects.S \
    gui/core/dirty.S \
    gui/core/subject.S \
    gui/core/fb_draw.S

LOG=build/test_gui_dirty_subjects.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "DIRTY_SUBJ_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
