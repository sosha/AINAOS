#!/bin/bash
# Unit test: memsvc AINA-FS persistence (#142).
#
# Boots the llmfself image (kernel shell + ainafs + FSRAM_SELFTEST,
# RAM FS image at 0x46000000) and drives the EL1 shell:
#   aimem pk1 pv1   store (write-through to /memsvc.bin)
#   aimem pk1       query -> pv1 (SHM path)
#   memwipe         TEST ONLY: zero SHM table+magic, clear load flag,
#                   kill the daemon (simulates cold-reboot SHM loss)
#   aimem pk1       query -> pv1 (daemon relaunched, table reloaded
#                   from /memsvc.bin by memsvc_persist_load)
#   aimem nope      -> not found (reload did not invent entries)
#
# No device use; QEMU only (PLATFORM=qemu forced).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_memsvc_persist =="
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

for i in $(seq 1 150); do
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

# The queried value is printed on its own line; the command echo also
# contains it, so count value lines rather than grepping the string.
expect_value() {
    local n
    n=$(grep -cE '^pv1' "$log" 2>/dev/null || true)
    [ "$n" -ge "$1" ] && ok "$2" || bad "$2 (pv1 lines=$n < $1)"
}

sh_send "aimem pk1 pv1" || bad "aimem store timed out"
expect "aimem stored OK" "store acknowledged (write-through)"

sh_send "aimem pk1" || bad "aimem query timed out"
expect_value 1 "query hits in SHM before wipe"

sh_send "memwipe" || bad "memwipe timed out"
expect "memwipe: ok" "memwipe ran"

sh_send "aimem pk1" || bad "post-wipe query timed out"
expect_value 2 "value survives wipe (reloaded from /memsvc.bin)"

sh_send "aimem nope" || bad "negative query timed out"
expect "aimem not found" "unknown key still not found after reload"

exec 3>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (memsvc AINA-FS persistence #142)"
    exit 0
fi
echo "--- boot log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
