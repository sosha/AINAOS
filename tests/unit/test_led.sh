#!/bin/bash
# Unit test: panic blink channel via MT6331 vibrator LDO (#18).
#
# Boots the ledelf image (-DLED_HAL_TEST): hal/led_hal.S drives a
# fake PMIC regfile (DIGLDO_CON12 EN bit10 / DIGLDO_CON20 VOSEL)
# and logs every CON12 write as an EN transition. The `ledtest`
# shell command runs led_selftest: init selects stock VOSEL=5 and
# EN=0, four toggles log 1,0,1,0 (the panic_blink pulse train),
# led_set drives both ways, and led_heartbeat is one bounded
# pulse that ends OFF (the boot path must not leave the motor on).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_led =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu ledelf >/dev/null \
    && ok "ledelf image built" || { echo "  FAIL: ledelf build"; exit 1; }

elf=build/ainaos.qemu.ledelf.elf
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
    local cmd=$1 before p i
    before=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
    printf '%s\r' "$cmd" >&4
    for i in $(seq 1 200); do
        p=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
        if [ "$p" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

wait_for 'AINAOS> ' 300 || true
send "ledtest"

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

for c in init toggle set heartbeat; do
    grep -qF "ledtest: $c ... ok" "$log" \
        && ok "case $c" || bad "case $c missing/failing"
done
grep -qF "ledtest: PASS" "$log" \
    && ok "selftest overall PASS" || bad "ledtest PASS line missing"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (vibrator blink channel vs fake PMIC #18)"
    exit 0
fi
echo "--- ledtest log tail ---"
tail -30 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
