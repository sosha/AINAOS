#!/bin/bash
# Unit test: built-in Stoundi app (screen 12) launch -> type -> reply.
#
# Boots the QEMU kernshell (āinaUI HOME boot default), launches the pre-installed
# LLM app by tapping its HOME tile (hit 47), types "status" on the on-screen
# QWERTY keyboard (tap hits = ASCII chars), taps ASK (hit 202), and verifies the
# resident EL0 transformer daemon produced the structured reply and the app
# copied it into its display state. Also exercises BACK (HOME button), relaunch
# state reset, DEL/SPACE/CLEAR, and a free-form typed question ("hello").
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_llm_app =="
fail=0

FB_BASE=0x48000000
FB_WIDTH=1440
FB_HEIGHT=2560
FB_STRIDE=$((FB_WIDTH * 4))
peek_at() { printf 'peek 0x%x' $((FB_BASE + $2 * FB_STRIDE + $1 * 4)); }

# Build with the AI supervisor task enabled (PWRKEY_HAL_TEST, the QEMU default,
# compiles it out); the supervisor spawns the resident EL0 LLM daemon like the
# MT6795 kernshell boot does.
make --no-print-directory PLATFORM=qemu KSHELL_TEST_FLAGS= -B kernshell >/dev/null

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

# Byte-at-a-time TX (5ms apart) to avoid overrunning the PL011 RX FIFO.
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
    for i in $(seq 1 240); do
        p=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
        if [ "$p" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

addr_of() {
    nm build/ainaos.qemu.kshell.elf 2>/dev/null | awk -v s="$1" '$3==s{print $1}'
}

wait_for 'AINAOS> ' 100 || true
wait_for 'AISVC: aiinfer pid=' 200 || true
send "debug on"             || true
send "ui 48000000"          || true

ui_screen_addr=$(addr_of g_ui_screen)
state_addr=$(addr_of g_llm_state)
len_addr=$(addr_of g_llm_len)
reply_addr=$(addr_of g_llm_reply)
prompt_addr=$(addr_of g_llm_prompt)
if [ -z "$ui_screen_addr" ] || [ -z "$state_addr" ] || [ -z "$len_addr" ] || [ -z "$reply_addr" ] || [ -z "$prompt_addr" ]; then
    echo "  FAIL: LLM app symbols missing from kernshell ELF"
    fail=1
fi

# ---- Boot default is āinaUI HOME (screen 6); LLM tile row 6 left (2x1). ----
send "$(peek_at 720 110)"   || true     # black HOME canvas gap
send "$(peek_at 432 2320)"  || true     # white terminal glyph on the Stoundi tile
send "tap 484 2370"         || true     # Stoundi tile center -> hit 47
wait_for 'tap: hit=47' 100 || true
send "peek 0x$ui_screen_addr" || true   # screen 12 active

# ---- Chat screen rendered: header + keyboard key background --------------
send "$(peek_at 720 30)"    || true     # header card C_CARD 0xFF1E1E1E
send "$(peek_at 90 1320)"   || true     # 'q' key fill C_PAPER 0xFFE8F0F3

# ---- Type "status" on the on-screen QWERTY keyboard -----------------------
# row0: q..p start x=26; row1: a..l start x=96; key centers +64; y centers.
send "tap 300 1650"         || true     # s = 115
send "tap 650 1410"         || true     # t = 116
send "tap 160 1650"         || true     # a = 97
send "tap 650 1410"         || true     # t = 116
send "tap 930 1410"         || true     # u = 117
send "tap 300 1650"         || true     # s = 115
send "peek 0x$state_addr"   || true     # state=0 len=6
send "peek 0x$prompt_addr"  || true     # "status\0\0"

# Shift is one-shot; symbols and number layouts are persistent until toggled.
send "tap 850 2130"         || true     # clear
send "tap 80 1890"          || true     # SHIFT layout
send "tap 210 1410"         || true     # uppercase W
send "tap 850 2130"         || true     # clear
send "tap 80 2130"          || true     # QWERTY -> symbols
send "tap 50 1410"          || true     # symbol '1'
send "tap 80 2130"          || true     # symbols -> numbers
send "tap 1300 1410"        || true     # number '0'
send "tap 80 2130"          || true     # numbers -> QWERTY
send "tap 850 2130"         || true     # clear

# ---- ASK (hit 202): daemon runs transformer -> structured reply -----------
send "tap 300 1650"         || true     # type status again
send "tap 650 1410"         || true
send "tap 160 1650"         || true
send "tap 650 1410"         || true
send "tap 930 1410"         || true
send "tap 300 1650"         || true
send "tap 1206 2130"        || true
wait_for "LLM: prompt='status'" 300 || true
wait_for 'AINA:OK [ACT:SYS.INFO]' 300 || true
send "peek 0x$state_addr"   || true     # state=2 len=6
send "peek 0x$reply_addr"   || true     # "AINA:OK " little-endian

# ---- HOME button (hit 203) returns to āinaUI HOME; relaunch resets state ---
send "tap 1268 88"          || true
wait_for 'tap: hit=203' 100 || true
send "peek 0x$ui_screen_addr" || true   # screen 6
send "tap 484 2370"         || true     # launch again
wait_for 'tap: hit=47' 100 || true
send "peek 0x$state_addr"   || true     # reset -> state=0 len=0
send "peek 0x$ui_screen_addr" || true   # screen 12

# ---- CLEAR / DEL keyboard controls ----------------------------------------
send "tap 300 1650"         || true     # s
send "tap 650 1410"         || true     # t
send "tap 1316 1890"        || true     # DEL -> hit 200
send "peek 0x$state_addr"   || true     # len=1
send "tap 362 2130"         || true     # SPACE -> ASCII 32
send "peek 0x$state_addr"   || true     # len=2
send "tap 850 2130"         || true     # CLEAR -> hit 201
send "peek 0x$state_addr"   || true     # len=0

# ---- Free-form typed question ("hello") -----------------------------------
# topic cues h/o select the phone intent -> PHONE:UNAVAIL reply.
send "tap 860 1650"         || true     # h = 104
send "tap 370 1410"         || true     # e = 101
send "tap 1280 1650"        || true     # l = 108
send "tap 1280 1650"        || true     # l = 108
send "tap 1210 1410"        || true     # o = 111
send "tap 1206 2130"        || true     # ASK
wait_for "LLM: prompt='hello'" 300 || true
wait_for 'PHONE:UNAVAIL' 300 || true
send "peek 0x$state_addr"   || true     # state=2 len=5

exec 3>&- 2>/dev/null || true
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

expect_re() {
    local pat=$1 desc=$2
    if grep -Eq -- "$pat" "$log"; then
        echo "  ok: $desc"
    else
        echo "  FAIL: missing regex '$pat' ($desc)"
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

expect "AISVC: aiinfer pid="                              "supervisor spawned resident LLM daemon"
expect "tap: hit=47"                                      "HOME Stoundi tile launches app (hit 47)"
expect "= 0xFFFFFFFF"                                     "Stoundi launcher tile renders its terminal icon"
expect_re '= 0x[0-9A-Fa-f]{8}0000000C'                    "screen 12 active after tile tap"
expect "0xFF1E1E1EFF1E1E1E"                               "chat header card rendered"
expect "0xFFE8F0F3FFE8F0F3"                               "on-screen keyboard key rendered"
expect "tap: hit=115"                                     "keyboard tap emits 's' (ASCII 115)"
expect "tap: hit=116"                                     "keyboard tap emits 't' (ASCII 116)"
expect "tap: hit=97"                                      "keyboard tap emits 'a' (ASCII 97)"
expect "tap: hit=117"                                     "keyboard tap emits 'u' (ASCII 117)"
expect "tap: hit=204"                                     "SHIFT layout control is delivered"
expect "tap: hit=87"                                      "shifted keyboard tap emits 'W' (ASCII 87)"
expect "tap: hit=205"                                     "layout control is delivered"
expect "tap: hit=49"                                      "symbols layout emits '1' (ASCII 49)"
expect "tap: hit=48"                                      "numbers layout emits '0' (ASCII 48)"
expect "= 0x0000000600000000"                             "prompt length 6, idle state after typing status"
expect "= 0x0000737574617473"                             "prompt buffer holds 'status'"
expect "tap: hit=202"                                     "ASK button tap (hit 202)"
expect "LLM: prompt='status'"                             "typed question reaches resident LLM daemon"
expect "AINA:OK [ACT:SYS.INFO]"                           "LLM daemon returned structured reply"
expect "= 0x0000000600000002"                             "app state 2 = reply after ASK"
expect "= 0x204B4F3A414E4941"                             "app copied 'AINA:OK ' reply for display"
expect "tap: hit=203"                                     "HOME button returns to launcher (hit 203)"
expect_re '= 0x[0-9A-Fa-f]{8}00000006'                    "BACK returns to āinaUI HOME (screen 6)"
expect_count "tap: hit=47" 2                              "app relaunches from HOME tile"
expect "= 0x0000000000000000"                             "relaunch resets prompt/state"
expect "tap: hit=200"                                     "DEL key tap (hit 200)"
expect "tap: hit=32"                                      "SPACE key tap emits ASCII 32"
expect "tap: hit=201"                                     "CLEAR key tap (hit 201)"
expect "tap: hit=104"                                     "keyboard tap emits 'h' (ASCII 104)"
expect "tap: hit=111"                                     "keyboard tap emits 'o' (ASCII 111)"
expect "LLM: prompt='hello'"                              "free-form typed question reaches daemon"
expect "PHONE:UNAVAIL"                                    "free-form question gets a reply"
expect "= 0x0000000500000002"                             "app shows reply for free-form question"
expect_count "= 0x0000000000000000" 2                     "relaunch reset and CLEAR both zero state"

if grep -qF "AINAOS PANIC" "$log"; then
    echo "  FAIL: kernel panicked"
    fail=1
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (LLM app launch, on-screen keyboard typing, daemon reply)"
    exit 0
fi

echo "--- guest log ---"
cat "$log"
echo "RESULT: FAIL"
exit 1
