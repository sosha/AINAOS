#!/usr/bin/env bash
# Standalone unit test for pure reusable lib/*.S (including UTF-8 U+0101 'ā' and SPSC ring).
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_lib.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_lib.S lib/*.S

LOG=build/test_lib.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
if grep -q "LIB_TEST: PASS" "$LOG"; then
    echo "RESULT: PASS"
    exit 0
fi
echo "RESULT: FAIL"
exit 1
