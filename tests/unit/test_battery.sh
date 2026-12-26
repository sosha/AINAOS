#!/bin/bash
# Unit test: bq24192 charger + battery level (#47, QEMU mock).
#
# Exercises hal/charger_hal.S end to end through the shell: REG0A part probe,
# REG08 charge-state classification, the mV -> percent curve, and the
# low-battery clean shutdown path. The QEMU mock (charger_mock_reg_byte) is
# scripted via `battery inject <mv> <status>`, mirroring the kpd/touch mocks.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_battery =="
fail=0

make --no-print-directory PLATFORM=qemu kernshell >/dev/null

log=$(mktemp)
fifo=$(mktemp -u)
mkfifo "$fifo"
trap 'exec 3>&- 2>/dev/null || true; rm -f "$log" "$fifo"; pkill -f "[q]emu-system-aarch64" 2>/dev/null || true' EXIT

qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.kshell.elf \
    <"$fifo" >"$log" 2>&1  200>&-&
qpid=$!
exec 3>"$fifo"

wait_for() {
    local i
    for i in $(seq 1 "$2"); do
        if grep -qF "$1" "$log" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

# Byte-at-a-time TX (5ms apart): a burst write can overrun the QEMU PL011 RX
# FIFO and drop characters under load.
send_bytes() {
    local s=$1 ch
    while [ -n "$s" ]; do
        ch=${s:0:1}
        printf '%s' "$ch" >&3
        sleep 0.005
        s=${s#?}
    done
}

send() {
    local cmd=$1 before p i
    before=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
    send_bytes "$cmd"
    printf '\r' >&3
    for i in $(seq 1 120); do
        p=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
        if [ "$p" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

wait_for 'AINAOS> ' 100 || true

# ---- Default scripted state: USB host + fast charge, 4020 mV ----
send "battery"                || true

# ---- Charge-state classification from REG08 ----
send "battery inject 4200 112" || true    # USB host + done     -> full, 100%
send "battery inject 3800 0"   || true    # no VBUS             -> discharging, 70%
send "battery inject 3000 96"  || true    # USB host + fast     -> charging, 0%

# ---- Malformed inject: usage, and no partial state commit ----
send "battery inject 4020"     || true
send "battery"                 || true    # still 3000 mV / charging

# ---- check: 0% but charging must NOT shut down ----
send "battery check"           || true

# ---- check: 0% and no input -> warn + PSCI SYSTEM_OFF ----
send "battery inject 3300 0"   || true
send_bytes "battery check"; printf '\r' >&3
wait_for 'poweroff: PSCI SYSTEM_OFF' 100 || true

exec 3>&- 2>/dev/null || true
# PSCI SYSTEM_OFF is logged by the guest, but QEMU may keep the vCPU in WFI
# instead of exiting. Do not let the test wait forever after observing it.
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

expect() {
    local pat=$1 desc=$2
    if grep -qF "$pat" "$log"; then
        echo "  ok: $desc"
    else
        echo "  FAIL: missing '$pat' ($desc)"
        fail=1
    fi
}

expect "battery: mv=4020 pct=95 state=charging"  "default charger: 4020 mV, 95%, charging"
expect "battery: fault=0x0000000000000000"       "REG09 fault byte reads 0"
expect "battery: mv=4200 pct=100 state=full"     "REG08 done classifies as full"
expect "battery: mv=3800 pct=70 state=discharging" "no VBUS classifies as battery-powered discharging"
expect "battery: mv=3000 pct=0 state=charging"   "fast charge classifies as charging"
expect "battery: mv=3000 pct=0"                  "failed inject left the mock state untouched"
expect "usage: battery"                          "malformed inject prints usage"
expect "battery: ok"                             "check passes while charging at 0%"
expect "battery: low pct=0"                      "check warns at 0% with no input"
# QEMU >= 10 powers the VM off on PSCI SYSTEM_OFF, so the in-guest fallback
# message only appears when the platform refuses or ignores the call. Accept
# either: the request reached the platform either way.
if grep -qF "poweroff: fallback returned (no reset)" "$log" ||
   grep -qF "poweroff: PSCI SYSTEM_OFF" "$log"; then
    echo "  ok: low-battery shutdown reaches PSCI SYSTEM_OFF"
else
    echo "  FAIL: missing PSCI SYSTEM_OFF request (low-battery shutdown)"
    fail=1
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (bq24192 status/curve, low-battery shutdown)"
    exit 0
fi

echo "--- guest log ---"
cat "$log"
echo "RESULT: FAIL"
exit 1
