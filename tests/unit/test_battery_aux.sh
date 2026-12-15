#!/bin/bash
# Unit test: MT6332 AUXADC BATSNS battery_mv sequence (#47).
#
# Boots the batauxelf image (-DBAT_AUXADC_TEST): hal/charger_hal.S
# runs the real stock battery_mv sequence (BATSNS_EN, AP clock
# config, CLEAR/SET request, ready poll, raw*25/16 conversion)
# against a fake PMIC register file. `battery raw <n>` scripts the
# ADC0 raw value (0xFFFF = conversion never completes -> timeout).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_battery_aux =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu batauxelf >/dev/null \
    && ok "batauxelf image built" || { echo "  FAIL: batauxelf build"; exit 1; }

elf=build/ainaos.qemu.batauxelf.elf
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

send "battery raw 2572"
send "battery"
send "battery raw 2048"
send "battery"
send "battery raw 65535"
send "battery"

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

grep -qF "battery: raw=2572" "$log" \
    && ok "battery raw injection accepted" || bad "raw injection missing"
grep -qF "mv=4018 pct=95" "$log" \
    && ok "raw 2572 -> 4018 mV / 95 pct (x25/16)" || bad "4018mV conversion wrong"
grep -qF "mv=3200 pct=0" "$log" \
    && ok "raw 2048 -> 3200 mV / 0 pct" || bad "3200mV conversion wrong"
grep -qF "mv=unknown" "$log" \
    && ok "never-ready conversion times out to unknown" || bad "timeout path missing"

if [ "$fail" -ne 0 ]; then
    echo "--- guest log ---"
    cat "$log"
    rm -rf "$tmp"
    echo "RESULT: FAIL"
    exit 1
fi
rm -rf "$tmp"
echo "RESULT: PASS (AUXADC BATSNS battery_mv #47)"
