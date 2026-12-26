#!/bin/bash
# Unit test: UTF-8 decoder + draw integration (#154).
#
# Boots the kernshell image, sets the fake framebuffer (`ui
# 48000000`), then runs `utf8test`: an 8-case decode table (ASCII,
# valid 2-byte é/è, 3-byte €, 4-byte emoji, stray continuation,
# truncated lead, overlong C0) verifying codepoint + consumed
# length, then draws "é" through fb_draw_text_aa and reads back a
# known solid core pixel ((104,123) for origin (100,100) size 48:
# em 44, bearing 2, top 34, host-verified core col2/row19).
#
# No device use; QEMU only (PLATFORM=qemu forced).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_utf8 =="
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

sh_send "utf8test" || bad "utf8test timed out"

expect "utf8test: PASS" "decode table (8 cases) + é draw core pixel white"

exec 3>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (UTF-8 decode + Latin-1 draw path #154)"
    exit 0
fi
echo "--- boot log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
