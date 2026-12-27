#!/usr/bin/env bash
# Standalone QEMU test for Q4_K, Q6_K, exp, softmax, matvec, KV sliding window,
# greedy sampler, and pluggable gguf_load_into_arena.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
python3 tools/gen_tiny_gguf.py --out build/tiny_fixture.gguf

ELF=build/test_ggml_full.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_ggml_full.S \
    lib/mem.S lib/gguf/parser.S lib/gguf/loader.S \
    lib/ggml_neon/kernels.S lib/ggml_neon/q4k_q6k.S \
    lib/ggml_neon/ops.S lib/ggml_neon/kv_sampler.S

LOG=build/test_ggml_full.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "GGML_FULL_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
