#!/bin/bash
# Unit test: asm TrueType rasterizer (gui/bridge/fb_ttf.S) alpha correctness.
#
# Boots the kernshell image, runs the `fonttest` shell probe (renders
# 'A'@48px and '8'@176px from the subset Segoe TTF via fb_ttf_render),
# and pins metrics + alpha CRC32 against the libschrift C reference
# (same subset font, SFT_DOWNWARD_Y, compiled -ffp-contract=off;
# reference CRCs 2a9bba6b / 4ecf62ce, printed uppercase by the guest).
#
# Regression covered: ttf_decode_outline used w21 (numContours) without
# saving x21, leaking it into fb_ttf_render's image pointer so alpha was
# written to physical 2/3 and the real buffer stayed zero.
#
# No device use; QEMU only (PLATFORM=qemu forced).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_font_ttf =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu kernshell >/dev/null \
    && ok "kernshell image built" || { echo "  FAIL: kernshell build"; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
log="$tmp/boot.log"
fifo="$tmp/fifo"

mkfifo "$fifo"
exec 3<>"$fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.kshell.elf \
    <"$fifo" >"$log" 2>&1 200>&-&
qpid=$!

for i in $(seq 1 200); do
    if grep -qF 'AINAOS> ' "$log" 2>/dev/null; then break; fi
    sleep 0.1
done
grep -qF 'AINAOS> ' "$log" 2>/dev/null \
    && ok "boot reached shell prompt" || bad "no shell prompt"

before=0
sh_send() {
    local s=$1 ch
    before=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
    while [ -n "$s" ]; do
        ch=${s:0:1}
        printf '%s' "$ch" >&3
        sleep 0.01
        s=${s#?}
    done
    printf '\r' >&3
    local i p
    for i in $(seq 1 300); do
        p=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
        if [ "$p" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

expect() {
    grep -qF "$1" "$log" && ok "$2" || bad "$2 (missing: $1)"
}

sh_send "fonttest" || bad "fonttest timed out"

expect "fonttest cp=65 px=48 glyph=34 advm=30960 w=32 h=35 b=0 top=34 crc=2A9BBA6B bad=0" \
    "'A'@48 metrics + alpha CRC match libschrift reference"
expect "fonttest cp=56 px=176 glyph=25 advm=94875 w=82 h=129 b=7 top=126 crc=4ECF62CE bad=0" \
    "'8'@176 metrics + alpha CRC match libschrift reference"
expect "fonttest cp=50 px=117 glyph=19 advm=63070 w=52 h=85 b=6 top=84 crc=1B5564EB bad=0" \
    "'2'@117 metrics + alpha CRC match libschrift reference"
expect "kern AV@48=-3281" "GPOS-synthesized legacy kern pair A-V = -140 units (#151)"
expect "measure0=101" "measure Hello @aa48 (#150 host parity)"
expect "measure1=119" "measure AVATo @aa48 incl. kern pairs (#150)"
expect "measure2=102" "measure école @aa48 via UTF-8 path (#150/#154)"
expect "measure3=104" "measure mwifi @aa48 (#150)"
expect "measure4=237" "measure digits @aa48 (#150)"
expect "measure5=0" "measure empty string = 0 (#150)"
expect "lineh aa48=48" "AA line height = dstcell (#150)"
expect "lineh classic3=24" "classic line height = 8*scale (#150)"
expect "width classic3 Hello=50" "classic-API width parity (#150)"
expect "fonttest: PASS" "fonttest probe passed"

exec 3>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (asm TTF rasterizer matches libschrift reference)"
    exit 0
fi
echo "--- boot log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
