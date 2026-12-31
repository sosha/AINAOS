#!/usr/bin/env bash
# Standalone unit test for g_board_desc validation (QEMU & MT6795) and lib/gguf/parser.S.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
python3 tools/gen_tiny_gguf.py --out build/tiny_fixture.gguf

for BOARD in qemu mt6795; do
    ELF="build/test_gguf_${BOARD}.elf"
    LOG="build/test_gguf_${BOARD}.log"
    aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
        -I. -T boot/linker.ld -o "$ELF" \
        tests/harnesses/test_gguf_board.S "platform/${BOARD}/board.S" lib/gguf/parser.S drivers/input/mtk_touch_ops.S
    rm -f "$LOG"
    timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
        -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true
    echo "== $BOARD =="
    cat "$LOG"
    grep -q "GGUF_BOARD_TEST: PASS" "$LOG" || { echo "RESULT: FAIL ($BOARD)"; exit 1; }
done

echo "RESULT: PASS"
