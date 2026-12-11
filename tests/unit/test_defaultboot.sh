#!/bin/bash
# Unit test: default boot is PID 1 init + EL0 shell service (#53).
#
# Boots the DEFAULT QEMU image (make build, no FS loader, no self-test
# defines beyond the default-boot ones) and verifies:
#   - the kernel boots embedded init as task 1 (EXEC: loaded task 1),
#   - init reports /init.conf unavailable on QEMU and falls back to its
#     compiled-in default table — which for the default-boot variant is
#     just {sh},
#   - the EL0 shell comes up (banner + "sh> " prompt) with NO EL1 kernel
#     shell prompt anywhere in the log,
#   - the shell answers commands (echo exact-line check),
#   - `exit` does NOT end supervision: init reaps status 0 and wraps the
#     table, respawning the shell (second banner, restart #1 again), and
#     there is no "INIT: PASS" — PID 1 never exits on the default boot.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_defaultboot =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
fifo=$(mktemp -u)
mkfifo "$fifo"
log="$tmp/defaultboot.log"
qpid=""
cleanup() {
    exec 3>&- 2>/dev/null || true
    [ -n "$qpid" ] && kill "$qpid" 2>/dev/null || true
    rm -rf "$tmp" "$fifo"
}
trap cleanup EXIT

make --no-print-directory PLATFORM=qemu build >/dev/null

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

# send <fd> <command> — send a line, then wait for the next sh> prompt
# (a fresh shell incarnation's prompt counts too).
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
    -nographic -nic none -kernel build/ainaos.qemu.elf \
    <"$fifo" >"$log" 2>&1  200>&-&
qpid=$!
exec 3>"$fifo"

if ! wait_for "sh> " 100; then
    bad "default boot never reached the EL0 shell prompt"
fi

send 3 "echo default-marker" || true
send 3 "exit"                || true   # wrap: shell respawns
send 3 "exit"                || true   # and again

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

check "EXEC: loaded task 1" "kernel booted init as PID 1 on the default image"
check "INIT: pid 1 online" "init verified it runs as PID 1"
check "INIT: /init.conf unavailable (using compiled-in services)" "QEMU fallback to compiled-in {sh} table"
check "sh: EL0 shell ready" "EL0 shell banner on default boot"
check_line "default-marker" "EL0 shell echo works on default boot"

banners=$(grep -cF "sh: EL0 shell ready" "$log" || true)
if [ "$banners" -ge 3 ]; then
    ok "shell respawned twice without init exiting (banner x$banners)"
else
    bad "expected >= 3 shell banners (boot + 2 respawns), saw $banners"
fi

restarts=$(tr -d '\r' <"$log" | grep -c 'exited status=0 restart #1' || true)
if [ "$restarts" -ge 2 ]; then
    ok "init reaped both shell exits and wrapped the table ($restarts)"
else
    bad "expected >= 2 reap+wrap cycles, saw $restarts"
fi

if grep -qF "AINAOS> " "$log"; then
    bad "EL1 kernel shell prompt present on default boot (should be init+sh)"
fi
if grep -qF "INIT: PASS" "$log"; then
    bad "init printed PASS/exited on default boot (PID 1 must never exit)"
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

echo "RESULT: PASS (default boot = PID 1 init + EL0 shell, respawn-forever #53)"
exit 0
