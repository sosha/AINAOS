#!/bin/bash
# Unit test: Slab-Metro framebuffer renderer, font blitter, and console capture (#38).
#
# Boots QEMU virt with 512M RAM, prints a console marker, renders the 1440x2560
# Slab-Metro dashboard at 0x48000000 via `ui 48000000`, and verifies pixel
# values across background, harness bar, Metro tiles, and rendered console text.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_fb =="
fail=0

# Phase 2 geometry: the fake FB mode set by `ui 48000000` is 1440x2560,
# so peek offsets are computed as y*stride + x*4 with stride = width*4
# (5760) instead of hard-coded absolute addresses.
FB_BASE=0x48000000
FB_WIDTH=1440
FB_HEIGHT=2560
FB_STRIDE=$((FB_WIDTH * 4))
peek_at() { printf 'peek 0x%x' $((FB_BASE + $2 * FB_STRIDE + $1 * 4)); }

make --no-print-directory PLATFORM=qemu kernshell >/dev/null

qemu() {
    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
        -nographic -nic none -kernel build/ainaos.qemu.kshell.elf 200>&-
}

wait_for() {
    local i
    for i in $(seq 1 "$3"); do
        if grep -qF "$2" "$1" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

prompt_count() {
    grep -oF 'AINAOS> ' "$1" 2>/dev/null | wc -l | tr -d ' '
}

send_bytes() {
    local fd=$1 s=$2 ch
    while [ -n "$s" ]; do
        ch=${s:0:1}
        printf '%s' "$ch" >&"$fd"
        sleep 0.01
        s=${s#?}
    done
}

send() {
    local log=$1 fd=$2 cmd=$3 before i
    before=$(prompt_count "$log")
    send_bytes "$fd" "$cmd"
    printf '\r' >&"$fd"
    for i in $(seq 1 120); do
        if [ "$(prompt_count "$log")" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

log=$(mktemp)
fifo=$(mktemp -u)
mkfifo "$fifo"
trap 'exec 3>&- 2>/dev/null || true; rm -f "$log" "$fifo"' EXIT

qemu <"$fifo" >"$log" 2>&1 &
qpid=$!
exec 3>"$fifo"

wait_for "$log" "AINAOS> " 100 || true
send "$log" 3 "ui"                    || true
send "$log" 3 "ui xyz"                || true
send "$log" 3 "echo fb-console-probe" || true
send "$log" 3 "ui 48000000"           || true
send "$log" 3 "screen diagnostics"  || true   # Phase 3: boot default is Lumen HOME; dashboard is Diagnostics
# Verify background ink (#141414 -> 0xFF141414), Harness tile orange (#FF6A2B),
# Core tile orange, the flat #1E1E1E telemetry tiles (IRQ/Memory/eMMC), the
# console tile + its PAPER header glyph, and the dark Settings tile (#125).
send "$log" 3 "$(peek_at 0 0)"       || true
send "$log" 3 "$(peek_at 20 270)"       || true
send "$log" 3 "$(peek_at 1000 298)"       || true
send "$log" 3 "$(peek_at 20 1204)"       || true
send "$log" 3 "$(peek_at 500 1204)"       || true
send "$log" 3 "$(peek_at 1000 1204)"       || true
send "$log" 3 "$(peek_at 900 2016)"       || true
send "$log" 3 "$(peek_at 34 1624)"       || true
send "$log" 3 "$(peek_at 500 2286)"       || true
# WP7 pivot header (#125 tranche 3): drawer closed -> CORE active (orange
# underline at y214..219); CAPTURE title has no underline yet (ink gap).
send "$log" 3 "$(peek_at 100 216)"       || true
send "$log" 3 "$(peek_at 300 216)"       || true
# Phone status strip (#124): SIM1 crossed-out slash + signal bars, battery.
send "$log" 3 "$(peek_at 1177 31)"       || true
send "$log" 3 "$(peek_at 1158 47)"       || true
send "$log" 3 "$(peek_at 1364 33)"       || true
# Metro tranche 2 (#125): lock screen (ink ground + orange pill),
# harness workspace (dark title/card/chips), CAPTURE drawer (dark card + lilac bar).
send "$log" 3 "screen lock"     || true
send "$log" 3 "ui"              || true
send "$log" 3 "$(peek_at 20 900)"    || true
send "$log" 3 "$(peek_at 100 2380)"  || true
send "$log" 3 "screen harness"  || true
send "$log" 3 "ui"              || true
send "$log" 3 "$(peek_at 1200 140)"   || true
send "$log" 3 "$(peek_at 100 300)"   || true
send "$log" 3 "$(peek_at 60 800)"    || true
send "$log" 3 "screen diagnostics" || true   # Phase 3: screen home = Lumen HOME now
send "$log" 3 "drawer capture"  || true
send "$log" 3 "ui"              || true
send "$log" 3 "$(peek_at 450 1110)"  || true
send "$log" 3 "$(peek_at 14 905)"    || true
# Pivot follows the open drawer: CAPTURE underline lilac, CORE underline gone.
send "$log" 3 "$(peek_at 300 216)"   || true
send "$log" 3 "$(peek_at 100 216)"   || true
# Tapping the CORE pivot title closes the drawer (hit 7); tiles return.
send "$log" 3 "tap 100 170"         || true
send "$log" 3 "$(peek_at 450 1110)"  || true
send "$log" 3 "$(peek_at 100 216)"   || true
# Toolkit demo screen (#56): title card + accent bar, panel outline,
# accent/dark buttons, demo tile - all from gui_fb_* primitives.
send "$log" 3 "screen demo"       || true
send "$log" 3 "ui"                || true
send "$log" 3 "$(peek_at 1200 140)"   || true
send "$log" 3 "$(peek_at 52 60)"     || true
send "$log" 3 "$(peek_at 100 201)"   || true
send "$log" 3 "$(peek_at 100 280)"   || true
send "$log" 3 "$(peek_at 730 280)"   || true
send "$log" 3 "$(peek_at 100 460)"   || true
# START status strip (#125 tranche 4): live HH:MM clock + battery fill.
send "$log" 3 "clock set 14:32:00"    || true
send "$log" 3 "screen start"          || true
send "$log" 3 "ui"                    || true
send "$log" 3 "$(peek_at 1260 48)"    || true
send "$log" 3 "$(peek_at 1356 40)"    || true
send "$log" 3 "$(peek_at 1373 40)"    || true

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

expect "ui: fb=0x0000000048000000"       "ui reports boot-published fake fb (platform_init, #56)"
expect "bad hex"                         "ui rejects malformed address"
expect "ui: fb=0x0000000048000000"       "ui rendered Slab-Metro dashboard at 0x48000000"
expect "peek 0x0000000048000000 = 0xFF141414FF141414" "background ink (#141414)"
expect "peek 0x000000004817BB50 = 0xFF2B6AFFFF2B6AFF" "orange Harness tile (#FF6A2B)"
expect "peek 0x00000000481A40A0 = 0xFF2B6AFFFF2B6AFF" "orange Core tile (#FF6A2B)"
expect "peek 0x000000004869D250 = 0xFF1E1E1EFF1E1E1E" "dark IRQ tile (#1E1E1E)"
expect "peek 0x000000004869D9D0 = 0xFF1E1E1EFF1E1E1E" "dark Memory tile (#1E1E1E)"
expect "peek 0x000000004869E1A0 = 0xFF1E1E1EFF1E1E1E" "dark eMMC tile (#1E1E1E)"
expect "peek 0x0000000048B13E10 = 0xFF1E1E1EFF1E1E1E" "dark Console tile (#1E1E1E)"
expect "peek 0x00000000488EBC88 = 0xFF1E1E1EFF1E1E1E" "console PAPER header glyph pixel (Segoe UI Regular)"
expect "peek 0x0000000048C8F2D0 = 0xFF1E1E1EFF1E1E1E" "dark Settings tile (#1E1E1E)"
# WP7 pivot header (#125 tranche 3): CORE active underline orange, CAPTURE
# underline absent (ink) while grid shows; lilac + ink-gap under CAPTURE
# drawer; CORE tap (hit 7) restores tiles + orange underline.
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 216*FB_STRIDE + 100*4))) = 0xFF2B6AFFFF2B6AFF" "pivot CORE underline orange (drawer closed) #125t3"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 216*FB_STRIDE + 300*4))) = 0xFF141414FF141414" "pivot CAPTURE underline absent (ink) #125t3"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 216*FB_STRIDE + 300*4))) = 0xFFFFB8C8FFFFB8C8" "pivot CAPTURE underline lilac (drawer open) #125t3"
expect "tap: hit=7"                                       "pivot CORE tap closes drawer (hit 7) #125t3"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 1110*FB_STRIDE + 450*4))) = 0xFF2B6AFFFF2B6AFF" "Phone tile orange restored after pivot CORE tap #125t3"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 31*FB_STRIDE + 1177*4))) = 0xFF2B6AFFFF2B6AFF" "SIM1 crossed-out slash orange (#124)"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 47*FB_STRIDE + 1158*4))) = 0xFFBCC5C9FFBCC5C9" "SIM1 signal bars muted (#124)"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 33*FB_STRIDE + 1364*4))) = 0xFFBCC5C9FFBCC5C9" "battery outline muted (#124)"
# Metro tranche 2 (#125): lock ink ground + orange pill, harness dark
# title/card/chip, drawer dark card + lilac accent bar.
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 900*FB_STRIDE + 20*4))) = 0xFF141414FF141414" "lock ink ground (no bands) #125t2"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 2380*FB_STRIDE + 100*4))) = 0xFF2B6AFFFF2B6AFF" "lock orange push-up pill #125t2"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 140*FB_STRIDE + 1200*4))) = 0xFF1E1E1EFF1E1E1E" "harness dark title bar #125t2 (TTF metrics)"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 300*FB_STRIDE + 100*4))) = 0xFF1E1E1EFF1E1E1E" "harness dark action card #125t2"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 800*FB_STRIDE + 60*4))) = 0xFF1E1E1EFF1E1E1E" "harness dark chip #125t2"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 1110*FB_STRIDE + 450*4))) = 0xFF1E1E1EFF1E1E1E" "drawer CAPTURE dark card #125t2"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 905*FB_STRIDE + 14*4))) = 0xFFFFB8C8FFFFB8C8" "drawer CAPTURE lilac accent bar #125t2"
# Toolkit demo screen (#56, docs/toolkit.md): gui_fb_* primitives only.
expect "screen: demo" "screen demo switches to toolkit demo (#56)"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 140*FB_STRIDE + 1200*4))) = 0xFF1E1E1EFF1E1E1E" "demo title card rect (#56, TTF metrics)"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 60*FB_STRIDE + 52*4))) = 0xFF2B6AFFFF2B6AFF" "demo orange accent bar (#56)"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 201*FB_STRIDE + 100*4))) = 0xFFE8F0F3FFE8F0F3" "demo panel PAPER outline (#56)"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 280*FB_STRIDE + 100*4))) = 0xFF2B6AFFFF2B6AFF" "demo accent button fill (#56)"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 280*FB_STRIDE + 730*4))) = 0xFF141414FF141414" "demo dark button fill (#56)"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 460*FB_STRIDE + 100*4))) = 0xFF141414FF141414" "demo tile ink fill (#56)"
# START live status strip (#125 tranche 4): clock set 14:32 renders a solid
# COL_HOME_MUTED glyph pixel; battery (mock 4020 mV = 95%) fills 19 of 20
# interior px: (1356,40) filled, (1373,40) last interior px still blank.
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 48*FB_STRIDE + 1260*4))) = 0xFFFDFAF7FFFDFAF7" "START live clock glyph (14:32) #125t4 (TTF full-coverage PAPER)"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 40*FB_STRIDE + 1356*4))) = 0xFF7B6B5BFF7B6B5B" "START battery fill interior 95% #125t4"
expect "peek 0x00000000$(printf '%08X' $((FB_BASE + 40*FB_STRIDE + 1373*4))) = 0xFF7B6B5BFFFDFAF7" "START battery fill ends at 95% #125t4"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (Slab-Metro tiles, harness bar, console buffer, RGBA8888 verified)"
    exit 0
fi

echo "--- guest log ---"
cat "$log"
echo "RESULT: FAIL"
exit 1
