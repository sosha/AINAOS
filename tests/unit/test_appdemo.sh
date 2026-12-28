#!/bin/bash
# Unit test: windowed EL0 demo app launch/close/input by touch (#56).
#
# Boots the QEMU kernshell (āinaUI HOME boot default), taps the HOME
# "AppDemo" tile to exec the embedded windowed EL0 app, checks the
# composited pixels (accent square orange -> lime after an in-window
# tap), routes an injected touch into the app (SYS_TOUCH_READ), then
# closes it with an outside tap and relaunches to prove HOME survives.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_appdemo =="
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

# Simulate MT6795's adjacent g_fb_ovl_en=1 so win_flush_current must
# load the 32-bit stride rather than combining both globals.
ovl_en_addr=$(nm build/ainaos.qemu.kshell.elf 2>/dev/null | awk '$3=="g_fb_ovl_en"{print $1}')
if [ -n "$ovl_en_addr" ]; then
    send "poke 0x$ovl_en_addr 1" || true
else
    echo "  FAIL: g_fb_ovl_en symbol not found in kernshell ELF"
    fail=1
fi

# Boot default is āinaUI HOME (screen 6). AppDemo tile: row 6 right cell,
# box x=968..1416 y=2208..2532 -> tap its center to launch (hit=45).
send "tap 1192 2370"        || true
wait_for 'APPDEMO: ready' 600 || true
send "$(peek_at 720 1360)"  || true   # window accent center: orange

# In-window tap via DSX mock inject: abs (720,1200) -> local (600,680).
send "touch inject 1 208 176 66" || true
wait_for 'APPDEMO: tap' 300 || true
send "$(peek_at 720 1360)"  || true   # accent cycled to lime
send "touch inject 0 44 44 17" || true
wait_for 'APPDEMO: up' 300 || true

# Outside tap closes the app (routed hit=46) and returns to HOME.
send "tap 60 300"           || true
wait_for 'win: close' 300 || true

# Relaunch from HOME proves close restored the launcher.
send "tap 1192 2370"        || true
wait_for 'win: launch pid=' 300 || true
send "tap 60 300"           || true
wait_for 'win: close' 300 || true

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

expect_count() {
    local pat=$1 min=$2 desc=$3 n
    n=$(grep -cF "$pat" "$log" 2>/dev/null || true)
    if [ "$n" -ge "$min" ]; then
        echo "  ok: $desc"
    else
        echo "  FAIL: count('$pat')=$n < $min ($desc)"
        fail=1
    fi
}

expect "tap: hit=45"                                    "AppDemo tile launches by touch (hit 45)"
expect "win: launch pid="                               "win_launch execs the demo app"
expect "APPDEMO: ready"                                 "EL0 app draws its window and starts"
expect "0xFF2B6AFFFF2B6AFF"                            "composited accent square is orange"
expect "touch: xy=720,1200"                            "in-window tap decoded at panel coords"
expect "APPDEMO: tap"                                  "app receives the routed touch (SYS_TOUCH_READ)"
expect "0xFF5EFFDFFF5EFFDF"                            "accent cycles to lime after tap (re-composited)"
expect "APPDEMO: up"                                   "finger-up routed to the app"
expect "win: close"                                    "outside tap closes the windowed app"
expect "tap: hit=46"                                   "routed taps report hit 46"
expect_count "APPDEMO: ready" 2                        "relaunch after close works (HOME restored)"
expect_count "win: close" 2                            "second close works"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (windowed EL0 app launch/touch/close by touch #56)"
    exit 0
fi

echo "--- guest log ---"
cat "$log"
echo "RESULT: FAIL"
exit 1
