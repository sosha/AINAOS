#!/bin/bash
# Unit test: boot-time type-ahead is not lost (issue #100).
#
# Bytes typed or piped while the machine is still booting must survive until
# the shell reads them. The bug was that PL011 RX was disabled during boot
# (UARTCR = UARTEN|TXE, RXE = 0), so anything sent before uart_rx_init() ran
# was discarded. Symptoms: `help` arrived as `elp`, and `zz` produced no echo.
#
# The line is written while the machine is still booting, before the shell
# prompt appears, and the shell must execute the whole command. The test image
# (`make typeaheadelf`) holds the CPU for ~300 ms right after uart_init()
# enables RX, giving the host a deterministic delivery window. Input is
# released only after the guest prints its first UART output, so it cannot race
# QEMU's own startup (bytes reaching a PL011 with RXE=0 are dropped by the
# device, which no kernel can recover). The check is not weakened: if
# uart_init() leaves RXE off, the bytes delivered during the hold are dropped
# and the commands never run.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_boot_typeahead =="
fail=0

make --no-print-directory PLATFORM=qemu typeaheadelf >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

# run_boot_input <line> — feed one line to the serial console while the machine
# is still booting, capture the transcript, and stop QEMU after a few seconds.
#
# QEMU reads stdin from a FIFO so the writer can hold the input back until the
# guest has enabled UART RX (proven by its first output). Opening the FIFO
# read-write avoids the usual open-for-read/open-for-write deadlock.
run_boot_input() {
    line="$1"
    : >"$log"
    fifo=$(mktemp -u)
    mkfifo "$fifo"

    exec 9<>"$fifo"
    timeout 5 qemu-system-aarch64 -M virt \
        -cpu cortex-a53 -m 512M -nographic -nic none \
        -kernel build/ainaos.qemu.typeahead.elf <&9 >"$log" 2>&1  200>&-&
    qpid=$!

    # Wait for the guest's first output. uart_init() runs immediately before it
    # and enables RX, so the console can no longer discard our bytes.
    for _ in $(seq 1 500); do
        grep -qF "AINAOS" "$log" && break
        kill -0 "$qpid" 2>/dev/null || break
        sleep 0.01
    done
    printf '%s\n' "$line" >&9
    exec 9>&-

    wait "$qpid" || true
    rm -f "$fifo"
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
