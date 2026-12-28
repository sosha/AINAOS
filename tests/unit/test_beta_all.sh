#!/usr/bin/env bash
# Run every standalone beta modular QEMU harness in one shot.
set -euo pipefail
cd "$(dirname "$0")/../.."

TESTS=(
    test_lib
    test_gguf_board
    test_phase3_core
    test_ggml_full
    test_gui_power
    test_phase5_stack
    test_boot_main
    test_llm_e2e
    test_phase9
    test_phase10
    test_phase11
    test_phase12
    test_phase13
    test_phase14
    test_phase15
    test_phase17
    test_phase18
    test_phase19
    test_phase21_entry
)

pass=0
for t in "${TESTS[@]}"; do
    echo "=== $t ==="
    bash "tests/unit/${t}.sh" | tail -n 2
    pass=$((pass + 1))
done
echo "BETA_ALL: ${pass}/${#TESTS[@]} PASS"
