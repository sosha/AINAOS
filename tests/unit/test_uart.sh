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

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_uart_putc =="

# Force the QEMU flavor: this test runs under qemu-system-aarch64 -M virt, 200>&-
# even when the outer `make test` was invoked with PLATFORM=mt6795.
make --no-print-directory PLATFORM=qemu build >/dev/null

# Capture through a file, not command substitution (issue #95): newer QEMU
# returns nothing through `$(...)` even though the guest writes the serial port.
log=$(mktemp)
trap 'rm -f "$log"' EXIT
set +e
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none \
    -kernel build/ainaos.qemu.elf </dev/null >"$log" 2>&1 200>&-
code=$?
set -e

if ! grep -q "AINAOS boot/start.S v0.1" "$log"; then
    # Show what actually came out to make the failure diagnosable.
    echo "RESULT: FAIL (no readable banner; qemu exit $code)"
    head -c 64 "$log" | od -An -tx1
    exit 1
fi
echo "  ok: boot banner received verbatim"

# MT6795 UART0 RX routing (#111, Phase 2 board_irq_init): the board hook
# must publish INTID 123 (stock DTB AP_UART0 SPI 91 + 32, 0x7b) to
# g_board_uart_intid and be called from boot/start.S (no 123/33 literal
# mov in start.S); the 16550 path must assert MCR.OUT2 (offset 0x10) and
# drain pre-route bytes, and GICD/GICC MMIO must stay 32-bit (no ldr/str
# xN via the x10 MMIO base register).
make --no-print-directory PLATFORM=mt6795 build >/dev/null
if aarch64-linux-gnu-objdump -d build/ainaos.mt6795.elf |
    sed -n '/<board_irq_init>:/,/^$/p' | grep -q '#0x7b' \
   && aarch64-linux-gnu-nm build/ainaos.mt6795.elf | grep -q ' g_board_uart_intid' \
   && grep -q 'bl board_irq_init' boot/start.S \
   && ! grep -Eq 'mov x0, #(123|33)' boot/start.S; then
    echo "  ok: mt6795 board_irq_init publishes INTID 123 (0x7b) via g_board_uart_intid"
else
    echo "  FAIL: mt6795 board_irq_init does not publish 123 to g_board_uart_intid"
    echo "RESULT: FAIL"
    exit 1
fi

rx16550=$(sed -n '/^rx_init_16550:/,/^rx_init_route:/p' hal/uart_hal.S)
if echo "$rx16550" | grep -q '#0x10' && echo "$rx16550" | grep -q 'bl uart_rx_irq'; then
    echo "  ok: 16550 rx_init sets MCR.OUT2 and drains FIFO before routing"
else
    echo "  FAIL: 16550 rx_init missing MCR.OUT2 / pre-route drain"
    echo "RESULT: FAIL"
    exit 1
fi

if grep -Eq '(ldr|str) x[0-9]+, \[x10' hal/gic_hal.S; then
    echo "  FAIL: 64-bit GIC MMIO access via x10 base in hal/gic_hal.S"
    echo "RESULT: FAIL"
    exit 1
fi
echo "  ok: GIC MMIO accesses are 32-bit"

echo "RESULT: PASS (boot banner verbatim; MT6795 UART0 RX INTID 123 + 16550 OUT2 #111)"
