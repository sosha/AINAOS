#!/usr/bin/env bash
# Standalone QEMU test for build_stamp corner layout & stoundi SMP row partitioner.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
python3 tools/gen_build_stamp.py --platform qemu --diag 0 --out build/build_stamp.inc

ELF=build/test_phase13.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase13.S \
    gui/widgets/build_stamp.S kernel/diag.S lib/str.S \
    user/services/stoundi_daemon/worker_smp.S

LOG=build/test_phase13.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE13_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
