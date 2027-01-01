#!/usr/bin/env bash
# Run every standalone beta modular QEMU harness in one shot.
# Reports a per-test pass/fail and always prints a summary, even when a
# harness fails (set -e would otherwise abort the loop mid-run).
set -uo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build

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
    test_gui_dirty_subjects
    test_ui_layout
    test_llm_app
)

pass=0
fail=0
for t in "${TESTS[@]}"; do
    echo "=== $t ==="
    if bash "tests/unit/${t}.sh" > "build/${t}.log" 2>&1; then
        pass=$((pass + 1))
        tail -n 2 "build/${t}.log"
    else
        fail=$((fail + 1))
        tail -n 5 "build/${t}.log"
        echo "    -> ${t}: FAILED"
    fi
done
echo "BETA_ALL: ${pass}/${#TESTS[@]} PASS, ${fail} FAILED"
[ "$fail" -eq 0 ]
