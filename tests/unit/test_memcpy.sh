#!/bin/bash
# Unit test: kernel memcpy correctness (#158 vectorization).
#
# Boots the llmfself image (kernel shell + AINA-FS, which owns
# memcpy; kernshell does not link ainfs), runs the `memcpytest`
# shell probe: 24
# (len, soff, doff) cases (lengths 0..1024 incl. 1/3/16/17/31/32/33/65
# tail shapes and unaligned src/dst offsets). Each case poisons dst
# with 0xA5, copies, then verifies bytes, return==dst, and head/tail
# poison untouched. Complements the AINA-FS file tests (test_storage,
# test_ainafs_*) which exercise memcpy at 4KiB block granularity.
#
# No device use; QEMU only (PLATFORM=qemu forced).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_memcpy =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu llmfself >/dev/null \
    && ok "llmfself image built" || { echo "  FAIL: llmfself build"; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
log="$tmp/boot.log"
fifo="$tmp/fifo"

python3 tools/mkfs_aina.py --blocks 2048 --inodes 512 --out "$tmp/fs.img" >/dev/null \
    && ok "fresh AINA-FS image" || { echo "  FAIL: mkfs_aina"; exit 1; }

mkfifo "$fifo"
exec 3<>"$fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$tmp/fs.img,addr=0x46000000" \
    -nographic -nic none -kernel build/ainaos.qemu.llmfs.elf \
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

sh_send "memcpytest" || bad "memcpytest timed out"

expect "memcpytest: PASS" "24 size/alignment cases copy correctly (bytes, ret, head/tail poison)"

exec 3>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (memcpy 32B-loop + tails correct for all cases #158)"
    exit 0
fi
echo "--- boot log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
