#!/bin/bash
# Unit test: wrapped text painter (#152).
#
# Boots the kernshell image, sets the fake framebuffer (`ui
# 48000000`), then runs `wraptest`: clears a black region and draws
# three corpus strings via fb_draw_text_wrapped_aa (x=100, size=48,
# max_px=200):
#   case0 "the quick brown fox jumps over the lazy dog" -> 5 lines
#   case1 36x'a' long token (mid-word break)           -> 5 lines
#   case2 "one two\nthree four five six" (forced break) -> 3 lines
# The probe prints per-case line counts (host-simulated with the
# same greedy algorithm) and scans every line band for white pixels
# at/after x=304 (overflow) and inside x<304 (drawn).
#
# No device use; QEMU only (PLATFORM=qemu forced).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_wrap =="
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

sh_send "wraptest" || bad "wraptest timed out"

expect "wrap0 lines=5" "paragraph wraps greedily at word boundaries (#152)"
expect "wrap1 lines=5" "36-char token breaks mid-word without wedging (#152)"
expect "wrap2 lines=3" "embedded newline forces a break (#152)"
expect "wraptest: PASS" "no line exceeds max_px, every line drawn"

exec 3>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (whitespace wrapping + long-word fallback #152)"
    exit 0
fi
echo "--- boot log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
