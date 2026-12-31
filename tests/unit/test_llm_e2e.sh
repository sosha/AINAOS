#!/usr/bin/env bash
# Standalone QEMU test for GGUF KV/tensor lookup, trig/RoPE, and GQA attention.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
python3 tools/gen_tiny_gguf.py --out build/tiny_fixture.gguf

ELF=build/test_llm_e2e.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_llm_e2e.S \
    lib/gguf/parser.S lib/gguf/kv_reader.S \
    lib/ggml_neon/kernels.S lib/ggml_neon/q4k_q6k.S \
    lib/ggml_neon/ops.S lib/ggml_neon/kv_sampler.S \
    lib/llm_arch/rope_attn.S

LOG=build/test_llm_e2e.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "LLM_E2E_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
