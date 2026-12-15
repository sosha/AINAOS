#!/bin/bash
# Unit test: MUSB EP0 control-transfer engine (#58 Phase 3).
#
# hal/usb_ep0.S implements the synchronous peripheral EP0 state
# machine (SETUP read/ack, IN data from the Phase 2 descriptor blob,
# OUT data for CDC line coding, status stages, SENDSTALL on unknown
# requests). The usbself image (-DUSB_EP0_TEST) swaps the HDRC regs
# for a fake regfile with FIFO capture; `usbtest` runs the in-kernel
# selftest: GET_DESCRIPTOR device/config, SET_ADDRESS, unknown-req
# stall, CDC GET_LINE_CODING.
#
# No device use; QEMU only (PLATFORM=qemu forced like test_reset).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_usb_ep0 =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu usbself >/dev/null \
    && ok "usbself image built" || { echo "  FAIL: usbself build"; exit 1; }

elf=build/ainaos.qemu.usbself.elf

tmp=$(mktemp -d)
fifo="$tmp/in.fifo"
log="$tmp/out.log"
mkfifo "$fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel "$elf" \
    <"$fifo" >"$log" 2>&1 &
qpid=$!
exec 4<>"$fifo"

wait_for() {
    local i
    for i in $(seq 1 "$2"); do
        if grep -qF "$1" "$log" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

send() {
    local cmd=$1 before p i ch
    before=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
    while [ -n "$cmd" ]; do
        ch=${cmd:0:1}
        printf '%s' "$ch" >&4
        sleep 0.005
        cmd=${cmd#?}
    done
    printf '\r' >&4
    for i in $(seq 1 200); do
        p=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
        [ "$p" -gt "$before" ] && return 0
        sleep 0.1
    done
    return 1
}

wait_for 'AINAOS> ' 300 || true
send "usbtest" || true

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

for c in getdesc-device getdesc-config set-address unknown-stall get-line-coding bulk-init bulk-in bulk-out int-in irq-handler phy-clock phy-reset phy-poweron hs-slew bc12-sdp bc12-dcp bc12-cdp bc12-apple bc12-nonstd dma-tx dma-rx dma-abort cdc-tx cdc-rx cdc-reset cdc-frame; do
    grep -qF "usbtest: $c ... ok" "$log" \
        && ok "case $c" || bad "case $c missing/failing"
done
grep -qF "usbtest: PASS" "$log" \
    && ok "selftest overall PASS" || bad "usbtest PASS line missing"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (EP0 control transfers vs fake MUSB regs #58)"
    exit 0
fi
echo "--- usbtest log tail ---"
tail -30 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
