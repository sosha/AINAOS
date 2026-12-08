#!/bin/bash
# Unit test: UART output integrity (regression test for issue #90).
#
# Boots the QEMU payload and checks that the serial console carries the boot
# banner verbatim. A regression where uart_putc loaded the `is_pl011` flag into
# the character register replaced every byte with 0x01, so the banner never
# appeared. Capturing real QEMU output guards against that class of bug.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_uart_putc =="

# Force the QEMU flavor: this test runs under qemu-system-aarch64 -M virt,
# even when the outer `make test` was invoked with PLATFORM=mt6795.
make --no-print-directory PLATFORM=qemu build >/dev/null

# Capture through a file, not command substitution (issue #95): newer QEMU
# returns nothing through `$(...)` even though the guest writes the serial port.
log=$(mktemp)
trap 'rm -f "$log"' EXIT
set +e
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none \
    -kernel build/ainaos.qemu.elf </dev/null >"$log" 2>&1
code=$?
set -e

if grep -q "AINAOS boot/start.S v0.1" "$log"; then
    echo "RESULT: PASS (boot banner received verbatim)"
    exit 0
fi

# Show what actually came out to make the failure diagnosable.
echo "RESULT: FAIL (no readable banner; qemu exit $code)"
head -c 64 "$log" | od -An -tx1
exit 1
