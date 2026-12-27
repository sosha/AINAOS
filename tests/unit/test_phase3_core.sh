#!/usr/bin/env bash
# Standalone unit test for kernel/input/input_core.S, kernel/diag.S, and lib/ggml_neon/kernels.S.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
python3 tools/gen_build_stamp.py --platform qemu --diag 0 --out build/build_stamp.inc

ELF=build/test_phase3_core.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase3_core.S \
    kernel/input/input_core.S kernel/diag.S \
    lib/ring.S lib/str.S lib/ggml_neon/kernels.S lib/ggml_neon/q4k_q6k.S

LOG=build/test_phase3_core.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE3_CORE_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
