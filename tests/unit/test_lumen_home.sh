#!/bin/bash
# Unit test: Lumen HOME screen (screen 6, Phase 3) — black canvas, tab bar,
# rounded blue gradient Metro tiles, bottom nav — and that Diagnostics
# (screen 0, orange) is unchanged and reachable via Back nav / `harness`.
# Boot default must be HOME: the first peeks run with no `screen` command.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_lumen_home =="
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

# ---- Boot default = Lumen HOME (no screen command sent yet) ----
send "$(peek_at 5 5)"       || true     # tab bar: #0A0A0A @ alpha220 over black
send "$(peek_at 720 110)"   || true     # black canvas gap below tab bar
send "$(peek_at 200 121)"   || true     # Phone tile gradient top row (#00A0DC as AABBGGRR 0xFFDCA000)
send "$(peek_at 146 570)"   || true     # Calendar '2' TTF core (cell128 origin 120,550: em117 baseline651 bearing6 top84 -> image(126,567), core col20/21 row3)
if grep -qF "0xFFFFFFFFFFFFFFFF" "$log"; then
    echo "  ok: Calendar AA digit core is solid white (fb_draw_char_aa row-byte regression)"
else
    echo "  FAIL: Calendar AA digit core not white (fb_draw_char_aa row-byte regression)"
    fail=1
fi

# ---- Tile tap: pressed state darkens the gradient ----
send "tap 248 275"          || true     # Phone tile centre -> hit 30
send "$(peek_at 200 121)"   || true     # pressed: top colour darkened 20%

# ---- Tabs switch (Apps = coming-soon empty state) ----
send "tap 300 48"           || true     # Apps tab -> hit 26
send "$(peek_at 300 93)"    || true     # Apps underline accent #00A0DC
send "tap 100 48"           || true     # Home tab -> hit 25
send "$(peek_at 200 121)"   || true     # tiles back, press cleared
send "tap 900 48"           || true     # Settings tab -> hit 28
send "tap 100 48"           || true     # Home tab -> hit 25 (no on-screen nav bar; HW buttons below panel)

# ---- LONG VolDown -> Diagnostics (orange, untouched) ----
send "kpd 1 650"            || true     # LONG -> evt=4 -> Diagnostics
send "$(peek_at 0 0)"       || true     # Diagnostics ink canvas
send "$(peek_at 900 400)"   || true     # Diagnostics orange Harness tile (fill-only spot, #125t3 geometry)

# ---- Shell: screen home = Lumen, harness = Diagnostics ----
send "screen home"          || true
send "$(peek_at 720 110)"   || true     # Lumen black canvas again
send "harness"              || true
send "$(peek_at 0 0)"       || true     # Diagnostics ink again

# ---- Keypad on Lumen HOME: NEXT focus outline, LONG -> Diagnostics ----
send "screen home"          || true
send "kpd 1"                || true     # NEXT: focus Phone(0) -> Camera(1)
send "$(peek_at 501 125)"   || true     # Camera tile white focus outline
send "kpd 1 650"            || true     # LONG -> Diagnostics
send "$(peek_at 0 0)"       || true     # Diagnostics ink canvas

# ---- HW regression: fb_blend_fill stride load must be 32-bit ----
# g_fb_stride (u32) sits directly below g_fb_ovl_en (u32, =1 on MT6795,
# =0 on QEMU). A 64-bit load merged ovl_en into the stride high half:
# ~4 GiB stride, abort on tab-bar row 1, Lumen never blits (on-device
# boot hang, QEMU masked it). Simulate the HW neighbour value here.
ovl_en_addr=$(nm build/ainaos.qemu.kshell.elf 2>/dev/null | awk '$3=="g_fb_ovl_en"{print $1}')
if [ -n "$ovl_en_addr" ]; then
    send "poke 0x$ovl_en_addr 1" || true
    if send "screen home"; then
        echo "  ok: Lumen renders with g_fb_ovl_en=1 (HW blend_fill stride regression)"
    else
        echo "  FAIL: Lumen render hung with g_fb_ovl_en=1 (blend_fill stride regression)"
        fail=1
    fi
    send "$(peek_at 300 93)" || true     # Apps underline accent spot
else
    echo "  FAIL: g_fb_ovl_en symbol not found in kernshell ELF"
    fail=1
fi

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

expect "0xFF090909FF090909"   "boot default HOME: tab bar translucent #0A0A0A over black"
expect "0xFF000000FF000000"   "HOME canvas is solid black (no console/debug)"
expect "0xFFDCA000FFDCA000"   "Phone tile gradient top is accent blue (AABBGGRR 0xFFDCA000)"
expect "tap: hit=30"          "tap Phone tile hit id 30"
expect "0xFFB08000FFB08000"   "pressed tile darkened ~20% (blend black alpha 51)"
expect "tap: hit=26"          "tap Apps tab hit id 26"
expect "tap: hit=25"          "tap Home tab hit id 25"
expect "tap: hit=28"          "tap Settings tab hit id 28"
expect "0xFF141414FF141414"   "Diagnostics ink canvas unchanged after HOME round-trip"
expect "0xFF2B6AFFFF2B6AFF"   "Diagnostics orange tile unchanged (no blue in Diagnostics)"
expect "screen: home"         "screen home selects Lumen HOME"
expect "harness: diagnostics" "shell harness jumps to Diagnostics"
expect "kpd: evt=1"           "keypad NEXT on Lumen HOME emits event 1"
expect "0xFFFFFFFFFFFFFFFF"   "Lumen focus outline on Camera tile after NEXT"
expect "kpd: evt=4"           "keypad LONG on Lumen HOME emits event 4"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (Lumen HOME boot default, tabs/nav/tile taps, Diagnostics preserved)"
    exit 0
fi

echo "--- guest log ---"
cat "$log"
echo "RESULT: FAIL"
exit 1
