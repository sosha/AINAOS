#!/bin/bash
# Unit test: text truncation + tab stops (#155).
#
# Boots the kernshell image, sets the fake framebuffer (`ui
# 48000000`), then runs `truncatetest`:
#   trunc0: fb_draw_truncated("the quick brown fox…", max_px=200)
#           must return width <= 200
#   trunc1: "a\tb" measured at size 48 — tab jumps to next multiple
#           of 8*spacew
#   trunc2: "a\t\tb" — second tab stop at 2x that
#   trunc3: returned width and actual pixels stay within max_px
#   trunc4: ellipsis pixels are present only when text is truncated
#   trunc5: tab drawing at a nonzero origin matches measured tab stops
#   trunc6: narrow max_px does not underflow or draw out-of-bounds pixels
#
# No device use; QEMU only (PLATFORM=qemu forced).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_truncate =="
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

sh_send "ui 48000000" || bad "ui timed out"
expect "ui: fb=0x0000000048000000" "fake framebuffer published"

sh_send "truncatetest" || bad "truncatetest timed out"

expect "trunc0 w="      "fb_draw_truncated reports width (#155)"
expect "trunc1 tabw1 w=" "tab stop step measured (#155)"
expect "trunc2 tabw2 w=" "second tab stop step measured (#155)"
expect "trunc3 fits"    "truncated draw fits max_px (#155)"
expect "trunc4 ellipsis pixels" "truncated text renders its ellipsis"
expect "trunc5 tab draw aligned" "tab drawing matches measurement at nonzero x"
expect "trunc6 no unnecessary ellipsis" "fitting text omits the ellipsis"
expect "trunc7 narrow max draws nothing" "ellipsis wider than max_px draws nothing"
expect "truncatetest: PASS" "all truncation + tab-stop cases pass"

exec 3>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (ellipsis truncation + tab stops #155)"
    exit 0
fi
echo "--- boot log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
