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

echo "== test_fb =="
fail=0

make --no-print-directory PLATFORM=qemu kernshell >/dev/null

qemu() {
    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
        -nographic -nic none -kernel build/ainaos.qemu.kshell.elf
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
# Verify background ink (#141414 -> 0xFF141414), harness paper (#F3F0E8 -> 0xFFE8F0F3),
# Orange CORE tile (0xFF2B6AFF), Sky IRQ tile (0xFFFFD47F), Lilac MMU tile (0xFFFFB8C8),
# Lime eMMC tile (0xFF5EFFDF), and Console Orange header (0xFF2B6AFF).
send "$log" 3 "peek 0x48000000"       || true
send "$log" 3 "peek 0x4816db90"       || true
send "$log" 3 "peek 0x48233040"       || true
send "$log" 3 "peek 0x48233b30"       || true
send "$log" 3 "peek 0x4841f2d0"       || true
send "$log" 3 "peek 0x4841fdc0"       || true
send "$log" 3 "peek 0x485fd510"       || true
send "$log" 3 "peek 0x48656e38"       || true
send "$log" 3 "peek 0x48c86bd0"       || true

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

expect "ui: fb=0x0000000000000000"       "ui reports null fb before setup"
expect "bad hex"                         "ui rejects malformed address"
expect "ui: fb=0x0000000048000000"       "ui rendered Slab-Metro dashboard at 0x48000000"
expect "peek 0x0000000048000000 = 0xFF141414FF141414" "background ink (#141414)"
expect "peek 0x000000004816DB90 = 0xFFE8F0F3FFE8F0F3" "harness bar paper (#F3F0E8)"
expect "peek 0x0000000048233040 = 0xFF2B6AFFFF2B6AFF" "orange CORE tile (#FF6A2B)"
expect "peek 0x0000000048233B30 = 0xFFFFD47FFFFFD47F" "sky IRQ tile (#7FD4FF)"
expect "peek 0x000000004841F2D0 = 0xFFFFB8C8FFFFB8C8" "lilac MMU tile (#C8B8FF)"
expect "peek 0x000000004841FDC0 = 0xFF5EFFDFFF5EFFDF" "lime eMMC tile (#DFFF5E)"
expect "peek 0x00000000485FD510 = 0xFF2B6AFFFF2B6AFF" "console orange header"
expect "peek 0x0000000048656E38 = 0xFFE8F0F3FFE8F0F3" "console captured font glyph pixel"
expect "peek 0x0000000048C86BD0 = 0xFFFFB8C8FFFFB8C8" "bottom Lumen CAPTURE tab (#C8B8FF)"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (Slab-Metro tiles, harness bar, console buffer, RGBA8888 verified)"
    exit 0
fi

echo "--- guest log ---"
cat "$log"
echo "RESULT: FAIL"
exit 1
