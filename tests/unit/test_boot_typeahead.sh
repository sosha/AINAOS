#!/bin/bash
# Unit test: boot-time type-ahead is not lost (issue #100).
#
# Bytes typed or piped while the machine is still booting must survive until
# the shell reads them. The bug was that PL011 RX was disabled during boot
# (UARTCR = UARTEN|TXE, RXE = 0), so anything sent before uart_rx_init() ran
# was discarded. Symptoms: `help` arrived as `elp`, and `zz` produced no echo.
#
# This feeds a line to QEMU's stdin immediately (before the prompt appears),
# exactly like `printf 'zz\n' | qemu ...`, and requires the shell to execute
# the whole command.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_boot_typeahead =="
fail=0

make --no-print-directory PLATFORM=qemu build >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

# run_boot_input <line> — pipe one line straight into the serial console at
# boot, capture the transcript, and stop QEMU after a few seconds.
run_boot_input() {
    : >"$log"
    printf '%s\n' "$1" | timeout 5 qemu-system-aarch64 -M virt \
        -cpu cortex-a53 -m 512M -nographic -nic none \
        -kernel build/ainaos.qemu.elf >"$log" 2>&1 || true
}

# `zz` is the exact case that produced no echo at all before the fix. Reaching
# "unknown command: zz" proves both characters and the newline survived boot.
run_boot_input "zz"
if grep -qF "unknown command: zz" "$log"; then
    echo "  ok: boot-time 'zz' reached the shell"
else
    echo "  MISSING: 'zz' typed during boot was not executed"
    fail=1
fi

# `help` is the case that arrived as `elp` before the fix. Requiring the full
# command table proves the leading character was not dropped.
run_boot_input "help"
if grep -qF "commands:" "$log"; then
    echo "  ok: boot-time 'help' printed the command table"
else
    echo "  MISSING: 'help' typed during boot was truncated or dropped"
    fail=1
fi
if grep -qF "unknown command: elp" "$log"; then
    echo "  MISSING: 'help' lost its leading byte (still 'elp')"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log (last run) ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (boot-time type-ahead preserved)"
