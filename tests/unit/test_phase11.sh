#!/usr/bin/env bash
# Standalone QEMU test for sched_yield_safe (DAIF.I invariant), label widget,
# and longest-match vocab_lookup tokenizer.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_phase11.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase11.S \
    kernel/sched/yield_safe.S gui/widgets/label.S \
    lib/tokenizer/vocab_lookup.S lib/str.S

LOG=build/test_phase11.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE11_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
