#!/bin/bash
# Unit test: exec distinct service binaries by path from AINA-FS (#53).
#
# Builds the init+FS acceptance image (make initfself) with a RAM-stub
# AINA-FS image whose /init.conf is:
#     service custom
#     service sh
# and which also carries the EL0 shell flat image at /bin/custom
# (build/sh.aina, produced by the same build).
#
# Expected supervision:
#   - spawn "custom": init finds /bin/custom on AINA-FS, loads it into
#     its exec buffer and SYS_EXECs it (log: "INIT: loading /bin/custom
#     from AINA-FS"). The binary is the sh image, so the EL0 shell banner
#     + prompt appear — the embedded fallback for a non-"sh" name would
#     be the svc image, whose unknown-mode exits silently with no banner,
#     so the banner proves distinct-binary-by-path exec. The test drives
#     echo/exit; init reaps status 0 (restart #1).
#   - spawn "sh": /bin/sh is absent, so init silently falls back to the
#     embedded shell image (second banner, and the loading line appears
#     exactly once). exit -> restart #2 -> orphan drain -> PASS.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_execpath =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
fifo=$(mktemp -u)
mkfifo "$fifo"
log="$tmp/execpath.log"
qpid=""
cleanup() {
    exec 3>&- 2>/dev/null || true
    [ -n "$qpid" ] && kill "$qpid" 2>/dev/null || true
    rm -rf "$tmp" "$fifo"
}
trap cleanup EXIT

make --no-print-directory PLATFORM=qemu initfself >/dev/null
if [ ! -f build/sh.aina ]; then
    bad "make initfself did not produce build/sh.aina"
    echo "RESULT: FAIL"
    exit 1
fi

# 2048 FS blocks (8 MiB) to match the FSRAM boot mount (16384 sectors).
printf 'service custom\nservice sh\n' > "$tmp/init.conf.host"
python3 tools/ainafs.py mkfs --blocks 2048 --inodes 512 "$tmp/fs.img" >/dev/null
python3 tools/ainafs.py mkdir "$tmp/fs.img" /bin >/dev/null
python3 tools/ainafs.py write "$tmp/fs.img" build/sh.aina /bin/custom >/dev/null
python3 tools/ainafs.py write "$tmp/fs.img" "$tmp/init.conf.host" /init.conf >/dev/null

# wait_for <fixed-string> <tenths>
wait_for() {
    local i
    for i in $(seq 1 "$2"); do
        if grep -qF "$1" "$log" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

prompt_count() {
    grep -oF 'sh> ' "$log" 2>/dev/null | wc -l | tr -d ' '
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

# send <fd> <command> — send a line, then wait for the next sh> prompt.
send() {
    local fd=$1 cmd=$2 before i
    before=$(prompt_count)
    send_bytes "$fd" "$cmd"
    printf '\r' >&"$fd"
    for i in $(seq 1 80); do
        if [ "$(prompt_count)" -gt "$before" ]; then return 0; fi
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

if ! wait_for "sh> " 100; then
    bad "shell prompt never appeared (custom from FS or sh fallback)"
fi

send 3 "echo fs-marker" || true
send 3 "exit"           || true   # custom (from /bin/custom) exits -> restart #1
send 3 "exit"           || true   # sh (embedded fallback) exits -> restart #2 -> PASS

wait_for "INIT: PASS supervision complete" 100 || true
exec 3>&-
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true
qpid=""

check() {
    if grep -qF "$1" "$log"; then ok "$2"; else bad "missing '$1' ($2)"; fi
}
check_line() {
    if tr -d '\r' <"$log" | grep -qxF "$1"; then ok "$2"; else bad "missing exact line '$1' ($2)"; fi
}

check "INIT: init.conf services=2" "init parsed custom+sh from /init.conf"
check "INIT: loading /bin/custom from AINA-FS" "init loaded the distinct /bin/custom binary by path"
loadings=$(grep -cF "INIT: loading /bin/" "$log" || true)
if [ "$loadings" -eq 1 ]; then
    ok "exactly one FS load (sh fell back to the embedded image)"
else
    bad "expected exactly 1 FS load line, saw $loadings"
fi
banners=$(grep -cF "sh: EL0 shell ready" "$log" || true)
if [ "$banners" -ge 2 ]; then
    ok "sh image ran twice (from FS for custom, embedded for sh; banner x$banners)"
else
    bad "expected >= 2 shell banners, saw $banners"
fi
check_line "fs-marker" "the /bin/custom shell actually executes commands"
check "INIT: svc pid=" "init logged service exits"
if grep -qE 'INIT: svc pid=[0-9]+ exited status=0 restart #1' "$log" &&
   grep -qE 'INIT: svc pid=[0-9]+ exited status=0 restart #2' "$log"; then
    ok "init reaped both exits (restart #1/#2)"
else
    bad "missing restart #1/#2 reap lines"
fi
check "INIT: PASS supervision complete" "init PASS after custom+sh sequence"

if grep -qF "INIT: svc exec FAILED" "$log"; then
    bad "a SYS_EXEC spawn failed"
fi
if grep -qF "using embedded image" "$log"; then
    bad "an FS load/exec failure was logged (expected clean loads/fallbacks)"
fi
if grep -qiE 'undefined instruction|unhandled exception|kernel panic' "$log"; then
    bad "kernel took an unhandled fault"
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (distinct service binary exec by AINA-FS path + embedded fallback #53)"
exit 0
