#!/bin/bash
# Unit test: polled-RX shell fallback (issue #22).
#
# The MT6795 UART IRQ is not wired yet, so uart_getc_nb falls back to polling
# the hardware FIFO. This builds the SHELL_POLLED image (same kernel sources,
# RX IRQ disabled) and checks that typed input still reaches the shell. It runs
# on the QEMU PL011, which exercises the same poll path the 16550 uses.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_shell_polled =="

make --no-print-directory PLATFORM=qemu shellpoll >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

{
    sleep 0.8
    printf 'echo polled-ok\r'; sleep 0.6
    printf 'uptime\r';         sleep 0.6
} | timeout 4 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
        -nographic -nic none -kernel build/ainaos.qemu.polled.elf >"$log" 2>&1 || true 200>&-

fail=0

if grep -qF "AINAOS> " "$log"; then
    echo "  ok: prompt"
else
    echo "  MISSING: prompt"
    fail=1
fi

if grep -qF "polled-ok" "$log"; then
    echo "  ok: echo via polled RX"
else
    echo "  MISSING: echo via polled RX"
    fail=1
fi

if grep -qE 'uptime: [0-9]+ ms ticks=[0-9]+' "$log"; then
    echo "  ok: uptime (timer still ticks in polled mode)"
else
    echo "  MISSING: uptime line"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (polled RX fallback)"
