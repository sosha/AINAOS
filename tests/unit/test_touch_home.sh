#!/bin/bash
# Unit test: MT6795 I2C + Synaptics DSX touch (#44/#45, QEMU mock) and the
# clean-blue HOME/START screen (#138 under #125). Diagnostics (screen 0)
# must remain the orange/ink dashboard: asserted via ink canvas + orange
# tile pixels and the unchanged screen 0 tap ids covered by test_gui.sh.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_touch_home =="
fail=0

FB_BASE=0x48000000
FB_WIDTH=1440
FB_HEIGHT=2560
FB_STRIDE=$((FB_WIDTH * 4))
peek_at() { printf 'peek 0x%x' $((FB_BASE + $2 * FB_STRIDE + $1 * 4)); }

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

# Byte-at-a-time TX (5ms apart, as in test_gui.sh): a burst write can
# overrun the QEMU PL011 RX FIFO and drop characters under load.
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

send "debug on"             || true
send "ui 48000000"          || true

# ---- HOME/START screen (#138) ----
send "screen start"         || true
send "$(peek_at 0 0)"       || true     # canvas cool white
send "$(peek_at 100 83)"    || true     # hairline rule
send "$(peek_at 900 500)"   || true     # AINA tile blue fill
send "$(peek_at 60 610)"    || true     # Phone tile blue fill
send "$(peek_at 60 1110)"   || true     # Camera white card
send "tap 800 300"          || true     # AINA -> 11
send "tap 1196 336"         || true     # All apps -> 12
send "tap 244 816"          || true     # Phone -> 13
send "tap 244 1296"         || true     # Camera -> 16
send "tap 1196 2256"        || true     # Settings -> 24
send "tap 720 40"           || true     # status strip -> 10

# ---- I2C scan (#44, QEMU stock-map mock) ----
send "i2c scan 2"           || true
send "i2c scan 0"           || true
send "i2c scan 9"           || true

# ---- Synaptics DSX probe + F11 poll/inject (#45, QEMU mock) ----
send "touch"                || true
send "touch inject 1 44 44 17" || true
send "touch poll"           || true
send "touch inject 0 44 44 17" || true

# ---- Keypad on HOME: NEXT moves focus (0=AINA -> 1=All apps after the
# poll tap above left focus on AINA), LONG returns to Diagnostics ----
send "screen start"         || true
send "kpd 1"                || true
send "$(peek_at 964 102)"   || true     # All apps focus outline (blue deep)
send "kpd 1 650"            || true     # LONG -> Diagnostics
send "$(peek_at 0 0)"       || true     # Diagnostics ink canvas
send "$(peek_at 900 400)"   || true     # Diagnostics orange Harness tile (fill-only spot, #125t3 geometry)

# ---- Shell aliases: diagnostics == 0, home stays 0 (#138 compat) ----
send "screen start"         || true
send "screen diagnostics"   || true
send "$(peek_at 0 0)"       || true
send "screen home"          || true

exec 3>&-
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

expect "screen: start"                                  "screen start selects HOME screen 5 (#138)"
expect "0xFFFDFAF7FFFDFAF7"                             "HOME canvas is cool white #F7FAFD"
expect "0xFFEFE4D9FFEFE4D9"                             "HOME status hairline #D9E4EF present"
expect "0xFFD47800FFD47800"                             "HOME AINA/Phone tiles are āinaUI blue #0078D4"
expect "0xFFFFFFFFFFFFFFFF"                             "HOME Camera card is white"
expect "tap: hit=11"                                    "HOME AINA tile hit id 11"
expect "tap: hit=12"                                    "HOME All apps tile hit id 12"
expect "tap: hit=13"                                    "HOME Phone tile hit id 13"
expect "tap: hit=16"                                    "HOME Camera tile hit id 16"
expect "tap: hit=24"                                    "HOME Settings tile hit id 24"
expect "tap: hit=10"                                    "HOME status strip hit id 10"
expect "i2c scan bus=2"                                 "i2c scan bus 2 header (#44)"
expect "i2c2 addr=0x20"                                 "i2c scan finds Synaptics DSX at 0x20 on bus 2"
expect "i2c2 addr=0x6b"                                 "i2c scan finds charger at 0x6b on bus 2"
expect "i2c2 addr=0x7f"                                 "i2c scan finds camera hw at 0x7f on bus 2"
expect "i2c0 addr=0x18"                                 "i2c scan finds bus 0 device 0x18"
expect "i2c0 addr=0x6d"                                 "i2c scan finds bus 0 device 0x6d"
expect "usage: i2c scan"                                "i2c scan rejects bus > 4 with usage"
expect "touch: I2C2 0x20 mfr_id=0x0000000000000001"     "DSX probe reads F01 manufacturer id (#45)"
expect "touch: prod=DSX-MOCK"                          "DSX probe reads F01 product id"
expect "touch: xy=300,300"                             "touch inject+poll decodes F11 coords and taps"
expect "touch: none"                                    "touch poll reports no finger when status bit clear"
expect "kpd: evt=1"                                     "keypad NEXT on HOME emits event 1"
expect "0xFF9E5A00FF9E5A00"                             "HOME focus outline moves to All apps tile (blue deep)"
expect "kpd: evt=4"                                     "keypad LONG on HOME emits event 4"
expect "0xFF141414FF141414"                             "LONG on HOME returns to Diagnostics ink canvas"
expect "0xFF2B6AFFFF2B6AFF"                             "Diagnostics orange tile unchanged after HOME round-trip"
expect "screen: diagnostics"                            "screen diagnostics alias selects screen 0"
expect "screen: home"                                   "screen home still selects Diagnostics (compat)"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (I2C scan, Synaptics DSX poll/inject, HOME screen, Diagnostics preserved)"
    exit 0
fi

echo "--- guest log ---"
cat "$log"
echo "RESULT: FAIL"
exit 1
