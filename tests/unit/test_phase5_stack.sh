#!/usr/bin/env bash
# Standalone QEMU test for arch_gemma3, button, status_bar_model, arm_arch_timer,
# input_fake, and stoundi_daemon/model_mgr (dual embedded + storage GGUF loading).
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
python3 tools/gen_tiny_gguf.py --out build/tiny_fixture.gguf

ELF=build/test_phase5_stack.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase5_stack.S \
    lib/mem.S lib/str.S lib/math.S lib/ring.S \
    lib/gguf/parser.S lib/gguf/loader.S \
    lib/ggml_neon/ops.S lib/ggml_neon/kernels.S lib/ggml_neon/q4k_q6k.S \
    lib/llm_arch/arch_gemma3.S \
    gui/widgets/button.S gui/widgets/status_bar_model.S \
    drivers/timer/arm_arch_timer.S drivers/input/input_fake.S \
    kernel/input/input_core.S \
    user/services/stoundi_daemon/model_mgr.S

LOG=build/test_phase5_stack.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE5_STACK_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
