#!/bin/bash
# Unit test: UART RX + interactive shell (issues #22 and #26).
#
# Boots the kernel-shell image (make kernshell), which runs the EL1
# shell as task 1, and scripts commands over the serial console. Verifies:
#   - the prompt appears (UART RX interrupt path works, not just polled TX),
#   - help/echo/history/uptime/tasks/mem/peek produce output,
#   - the `debug` gate disables and re-enables peek,
#   - up-arrow recalls the previous command,
#   - an unknown command is rejected,
#   - `panic` takes a fault and prints the dump (separate session).
#
# Input is synchronised on the prompt: the next command is sent only after the
# guest has finished the previous one, so the 16-byte UART FIFO never overflows
# while the shell prints long output.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_shell =="
fail=0

make --no-print-directory PLATFORM=qemu kernshell >/dev/null

qemu() {
    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
        -nographic -nic none -kernel build/ainaos.qemu.kshell.elf 200>&-
}

# wait_for <log> <fixed-string> <tenths>
wait_for() {
    local i
    for i in $(seq 1 "$3"); do
        if grep -qF "$2" "$1" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

# prompt_count <log>
prompt_count() {
    grep -oF 'AINAOS> ' "$1" 2>/dev/null | wc -l | tr -d ' '
}

# send_bytes <fd> <string> — write one byte at a time with a small gap so the
# 16-byte UART FIFO never overflows while the shell is busy printing.
send_bytes() {
    local fd=$1 s=$2 ch
    while [ -n "$s" ]; do
        ch=${s:0:1}
        printf '%s' "$ch" >&"$fd"
        sleep 0.01
        s=${s#?}
    done
}

# send <log> <fd> <command> — send a line, then wait for the next prompt.
send() {
    local log=$1 fd=$2 cmd=$3 before i
    before=$(prompt_count "$log")
    send_bytes "$fd" "$cmd"
    printf '\r' >&"$fd"
    for i in $(seq 1 80); do
        if [ "$(prompt_count "$log")" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

# --- main session --------------------------------------------------------
log=$(mktemp)
logr=$(mktemp)
logp=$(mktemp)
fifo=$(mktemp -u)
mkfifo "$fifo"
trap 'exec 3>&- 2>/dev/null || true; rm -f "$log" "$logr" "$logp" "$fifo"' EXIT

qemu <"$fifo" >"$log" 2>&1 &
qpid=$!
exec 3>"$fifo"

wait_for "$log" "AINAOS> " 100 || true
send "$log" 3 "help"            || true
send "$log" 3 "echo hello-aina" || true
send "$log" 3 "history"         || true
send "$log" 3 "uptime"          || true
send "$log" 3 "tasks"           || true
send "$log" 3 "mem"             || true
send "$log" 3 "debug off"       || true
send "$log" 3 "peek 0x40080000" || true
send "$log" 3 "debug on"        || true
send "$log" 3 "peek 0x40080000" || true
send "$log" 3 "nosuchcmd"       || true

exec 3>&-
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

check() {
    if grep -qF "$1" "$log"; then
        echo "  ok: $1"
    else
        echo "  MISSING: $1"
        fail=1
    fi
}

check "AINAOS> "
check "commands:"
check "uptime            ms since boot, ticks, idle time"
check "hello-aina"
check "unknown command: nosuchcmd"

if grep -qE 'uptime: [0-9]+ ms ticks=[0-9]+' "$log"; then
    echo "  ok: uptime line"
else
    echo "  MISSING: uptime line"
    fail=1
fi

if grep -qF "Tasks (id state prio cpu sp top used):" "$log"; then
    echo "  ok: tasks header"
else
    echo "  MISSING: tasks header"
    fail=1
fi

if grep -qE 'task 1 (RUNNING|READY)' "$log"; then
    echo "  ok: shell task listed"
else
    echo "  MISSING: shell task row"
    fail=1
fi

if grep -qE 'mem: bss_start=0x[0-9a-fA-F]+ bss_end=0x[0-9a-fA-F]+' "$log"; then
    echo "  ok: mem line"
else
    echo "  MISSING: mem line"
    fail=1
fi

if grep -qF "history:" "$log"; then
    echo "  ok: history header"
else
    echo "  MISSING: history header"
    fail=1
fi
if grep -qE '[0-9]+ +echo hello-aina' "$log"; then
    echo "  ok: history lists echo"
else
    echo "  MISSING: history entry"
    fail=1
fi

# Debug gate: peek is refused while off, then works again after `debug on`.
check "debug: 0"
check "peek/poke disabled (debug off)"
check "debug: 1"
if grep -qE 'peek 0x0000000040080000 = 0x[0-9a-fA-F]+' "$log"; then
    echo "  ok: peek after debug on"
else
    echo "  MISSING: peek output"
    fail=1
fi

# --- up-arrow recalls the previous command ------------------------------
fifo2=$(mktemp -u)
mkfifo "$fifo2"
trap 'exec 3>&- 4>&- 2>/dev/null || true; rm -f "$log" "$logr" "$logp" "$fifo" "$fifo2"' EXIT

qemu <"$fifo2" >"$logr" 2>&1 &
qpid=$!
exec 4>"$fifo2"

wait_for "$logr" "AINAOS> " 100 || true
send "$logr" 4 "echo recall-marker" || true
# Up arrow redraws the line; a newline then executes it again.
send_bytes 4 $'\033[A'
sleep 0.2
before=$(prompt_count "$logr")
printf '\r' >&4
for _ in $(seq 1 50); do
    [ "$(prompt_count "$logr")" -gt "$before" ] && break
    sleep 0.1
done
exec 4>&-
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

recalls=$(tr -d '\r' <"$logr" | grep -c '^recall-marker$' || true)
if [ "$recalls" -ge 2 ]; then
    echo "  ok: up-arrow re-executed the command ($recalls times)"
else
    echo "  MISSING: up-arrow recall (executed $recalls times)"
    fail=1
fi

# --- panic halts, so it gets its own run --------------------------------
fifo3=$(mktemp -u)
mkfifo "$fifo3"
trap 'exec 3>&- 4>&- 5>&- 2>/dev/null || true; rm -f "$log" "$logr" "$logp" "$fifo" "$fifo2" "$fifo3"' EXIT

qemu <"$fifo3" >"$logp" 2>&1 &
qpid=$!
exec 5>"$fifo3"
wait_for "$logp" "AINAOS> " 100 || true
send_bytes 5 "panic"
printf '\r' >&5
wait_for "$logp" "PANIC" 40 || wait_for "$logp" "ESR 0x" 10 || true
exec 5>&-
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

if grep -qF "panic: taking a synchronous fault" "$logp"; then
    echo "  ok: panic message"
else
    echo "  MISSING: panic message"
    fail=1
fi
if grep -qE 'ESR 0x|PANIC' "$logp"; then
    echo "  ok: fault dump after panic"
else
    echo "  MISSING: fault dump after panic"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (UART RX, prompt, commands, history, debug gate, panic)"
