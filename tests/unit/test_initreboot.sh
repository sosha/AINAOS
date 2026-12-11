#!/bin/bash
# Unit test: shutdown/reboot IPC from the EL0 shell to PID 1 init (#53).
#
# Boots the default QEMU image (PID 1 init + EL0 shell) twice:
#   1. `reboot`   — the shell prints its request, sends the "AINA_REBOOT"
#      IPC magic to PID 1 and exits; init reaps it, polls its mailbox,
#      logs "INIT: reboot requested by pid=N" and calls SYS_REBOOT. The
#      PSCI SYSTEM_RESET must take effect: a second "INIT: pid 1 online"
#      appears (guest restarted).
#   2. `poweroff` — same path with "AINA_POWEROFF" / SYS_POWEROFF. PSCI
#      SYSTEM_OFF normally exits QEMU; some firmware configs reset
#      instead, so either QEMU exiting or a second boot proves the
#      request reached the firmware (the INIT log line is asserted
#      strictly in both cases).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_initreboot =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
qpid=""
cleanup() {
    exec 3>&- 2>/dev/null || true
    [ -n "$qpid" ] && kill "$qpid" 2>/dev/null || true
    rm -rf "$tmp"
}
trap cleanup EXIT

make --no-print-directory PLATFORM=qemu build >/dev/null

log=""
fifo=""

# wait_for <fixed-string> <tenths>
wait_for() {
    local i
    for i in $(seq 1 "$2"); do
        if grep -qF "$1" "$log" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

count_str() {
    grep -cF "$1" "$log" 2>/dev/null || true
}

qemu_exited() {
    [ -n "$qpid" ] || return 1
    [ -d "/proc/$qpid" ] || return 0
    local state
    state=$(awk '{print $3}' "/proc/$qpid/stat" 2>/dev/null || echo X)
    [ "$state" = "Z" ]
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

# run_case <label> <cmd> <shell_line> <init_line> <fail_line> <mode: reset|exit_or_reset>
run_case() {
    local label=$1 cmd=$2 shell_line=$3 init_line=$4 fail_line=$5 mode=$6
    log="$tmp/$label.log"
    fifo="$tmp/$label.fifo"
    mkfifo "$fifo"

    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
        -nographic -nic none -kernel build/ainaos.qemu.elf \
        <"$fifo" >"$log" 2>&1  200>&-&
    qpid=$!
    exec 3>"$fifo"

    if ! wait_for "sh> " 100; then
        bad "$label: default boot never reached the EL0 shell prompt"
    fi
    send_bytes 3 "$cmd"
    printf '\r' >&3

    if ! wait_for "$shell_line" 50; then
        bad "$label: shell did not print its request line"
    fi
    if ! wait_for "$init_line" 100; then
        bad "$label: init did not log the request from its mailbox"
    fi

    # Wait for the firmware action: a second boot (SYSTEM_RESET) and/or
    # the QEMU process going away (SYSTEM_OFF).
    local action="" i online
    for i in $(seq 1 100); do
        online=$(count_str "INIT: pid 1 online")
        if [ "$online" -ge 2 ]; then
            action="guest reset (second INIT boot)"
            break
        fi
        if [ "$mode" = "exit_or_reset" ] && qemu_exited; then
            action="QEMU exited (SYSTEM_OFF)"
            break
        fi
        sleep 0.1
    done
    if [ -n "$action" ]; then
        ok "$label: firmware action observed ($action)"
    else
        bad "$label: no system action within 10 s (no second boot, QEMU still running)"
    fi

    if grep -qF "$fail_line" "$log"; then
        bad "$label: firmware refused the request ($fail_line)"
    fi

    exec 3>&- 2>/dev/null || true
    kill "$qpid" 2>/dev/null || true
    wait "$qpid" 2>/dev/null || true
    qpid=""
}

run_case reboot reboot \
    "reboot: asking PID 1" "INIT: reboot requested by pid=" \
    "INIT: SYS_REBOOT failed" reset
run_case poweroff poweroff \
    "poweroff: asking PID 1" "INIT: poweroff requested by pid=" \
    "INIT: SYS_POWEROFF failed" exit_or_reset

for f in "$tmp/reboot.log" "$tmp/poweroff.log"; do
    if grep -qiE 'undefined instruction|unhandled exception|kernel panic|AINAOS PANIC' "$f"; then
        bad "$(basename "$f"): kernel took an unhandled fault"
    fi
done

if [ "$fail" -ne 0 ]; then
    for f in "$tmp/reboot.log" "$tmp/poweroff.log"; do
        echo "--- $f ---"
        sed 's/\r$//' "$f" 2>/dev/null || true
    done
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (EL0 shell reboot/poweroff IPC -> PID 1 -> PSCI #53)"
exit 0
