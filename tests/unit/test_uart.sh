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

set +e
out=$(timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -display none -serial stdio -nic none \
    -kernel build/ainaos.qemu.elf 2>&1)
code=$?
set -e

if printf '%s' "$out" | grep -q "AINAOS boot/start.S v0.1"; then
    echo "RESULT: PASS (boot banner received verbatim)"
    exit 0
fi

# Show what actually came out to make the failure diagnosable.
echo "RESULT: FAIL (no readable banner; qemu exit $code)"
printf '%s' "$out" | head -c 64 | od -An -tx1
exit 1
