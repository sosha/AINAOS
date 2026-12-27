#!/usr/bin/env bash
# End-to-end QEMU test: āinaUI screen_mgr -> Stoundi screen -> keyboard widget ->
# stoundi_client -> SHM -> pure EL0 stoundi_daemon -> reply -> HOME return.
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p build
ELF=build/test_phase12.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none \
    -march=armv8-a -I. -T boot/linker.ld -o "$ELF" \
    tests/harnesses/test_phase12.S \
    drivers/bus/mtk_i2c_ops.S \
    gui/core/screen_mgr.S gui/widgets/keyboard.S \
    gui/client/stoundi_client.S gui/screens/stoundi.S \
    user/services/stoundi_daemon/daemon.S \
    lib/str.S lib/math.S

LOG=build/test_phase12.log
rm -f "$LOG"
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 128M \
    -nographic -nic none -kernel "$ELF" </dev/null >"$LOG" 2>&1 || true

cat "$LOG"
grep -q "PHASE12_TEST: PASS" "$LOG" || { echo "RESULT: FAIL"; exit 1; }
echo "RESULT: PASS"
