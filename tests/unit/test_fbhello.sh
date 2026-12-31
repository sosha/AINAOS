#!/bin/bash
# Unit test: EL0 framebuffer example app (#56 toolkit EL0 path).
#
# Builds the standalone flat EL0 app user/fbhello.S (libaina
# aina_fb_info/aina_fb_flush wrappers, direct mapped-FB writes,
# readback self-check), installs it as /bin/custom in a RAM AINA-FS
# image, and boots the init+FS acceptance image. Init must exec the
# distinct /bin/custom binary by path; fbhello draws a āinaUI-style
# composition (ink bg, orange border, card panel, lime accent,
# checker strip), flushes, reads pixels back and prints
# "FBHELLO: PASS" before exiting 0.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_fbhello =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
fifo=$(mktemp -u)
mkfifo "$fifo"
log="$tmp/fbhello.log"
qpid=""
cleanup() {
    exec 3>&- 2>/dev/null || true
    [ -n "$qpid" ] && kill "$qpid" 2>/dev/null || true
    rm -rf "$tmp" "$fifo"
}
trap cleanup EXIT

make --no-print-directory PLATFORM=qemu fbhello >/dev/null \
    && ok "fbhello.aina built" || { echo "  FAIL: fbhello build"; exit 1; }
make --no-print-directory PLATFORM=qemu initfself >/dev/null \
    && ok "initfself image built" || { echo "  FAIL: initfself build"; exit 1; }

printf 'service custom\nservice sh\n' > "$tmp/init.conf.host"
python3 tools/ainafs.py mkfs --blocks 2048 --inodes 512 "$tmp/fs.img" >/dev/null
python3 tools/ainafs.py mkdir "$tmp/fs.img" /bin >/dev/null
python3 tools/ainafs.py write "$tmp/fs.img" build/fbhello.aina /bin/custom >/dev/null
python3 tools/ainafs.py write "$tmp/fs.img" "$tmp/init.conf.host" /init.conf >/dev/null

wait_for() {
    local i
    for i in $(seq 1 "$2"); do
        if grep -qF "$1" "$log" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$tmp/fs.img,addr=0x46000000" \
    -nographic -nic none -kernel build/ainaos.qemu.initfs.elf \
    <"$fifo" >"$log" 2>&1  200>&-&
qpid=$!
exec 3>"$fifo"

if wait_for "FBHELLO: PASS" 300; then
    ok "fbhello drew + read back its composition (FBHELLO: PASS)"
else
    bad "fbhello PASS line never appeared"
fi

exec 3>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true
qpid=""

grep -qF "INIT: loading /bin/custom from AINA-FS" "$log" \
    && ok "init exec'd the distinct /bin/custom binary by path" \
    || bad "init did not load /bin/custom from AINA-FS"
if grep -qF "FBHELLO: FAIL" "$log"; then
    bad "fbhello reported FAIL (fb_info/draw/readback mismatch)"
fi
if grep -qE 'undefined instruction|unhandled exception|kernel panic' "$log"; then
    bad "kernel took an unhandled fault"
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log" | head -80
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (EL0 fbhello draws via mapped FB + flush, self-verified #56)"
exit 0
