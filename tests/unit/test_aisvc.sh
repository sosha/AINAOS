#!/bin/bash
# Unit test: isolated AI services (#142).
#
# 1. Permission gate: `cap CAM.OPEN` is a STUB entry -> cap_invoke
#    denies it (-EPERM), counts it (g_cap_denied), and the shell
#    prints the denial message. A LIVE entry (SYS.INFO) still runs.
# 2. Memory service: `aimem` shell command stores/queries through
#    the EL0 aimem service (user/memsvc.S) over its SHM mailbox.
# 3. Crash isolation: storing key CRASH faults the EL0 service on
#    purpose; the shell stays alive, the supervisor (kernel/aisvc.S)
#    respawns it, and the SHM-resident table still answers.
#
# No device use; QEMU only (kernshell image, PLATFORM=qemu forced).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_aisvc =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu kernshell >/dev/null \
    && ok "kernshell image built" || { echo "  FAIL: kernshell build"; exit 1; }

elf=build/ainaos.qemu.kshell.elf
denied_addr=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_cap_denied" {print "0x"$1}')
if [ -z "$denied_addr" ]; then
    echo "  FAIL: g_cap_denied symbol missing"
    exit 1
fi

tmp=$(mktemp -d)
fifo="$tmp/in.fifo"
log="$tmp/out.log"
mkfifo "$fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel "$elf" \
    <"$fifo" >"$log" 2>&1 &
qpid=$!
exec 4<>"$fifo"

wait_for() {
    local i
    for i in $(seq 1 "$2"); do
        if grep -qF "$1" "$log" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

send() {
    local cmd=$1 before p i ch
    before=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
    while [ -n "$cmd" ]; do
        ch=${cmd:0:1}
        printf '%s' "$ch" >&4
        sleep 0.005
        cmd=${cmd#?}
    done
    printf '\r' >&4
    for i in $(seq 1 200); do
        p=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
        if [ "$p" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

wait_for 'AISVC: aimem pid=' 300 && ok "supervisor spawned aimem" || bad "aimem spawn line missing"
wait_for 'AINAOS> ' 100 || true

send "debug on" || true
send "cap CAM.OPEN" || true
send "cap SYS.INFO" || true
send "peek $denied_addr" || true
send "aimem" || true
send "aimem color blue" || true
send "aimem color" || true
send "aimem missing" || true
# Crash the EL0 memory service; supervisor must respawn it and the
# SHM-resident table must still answer. Retry the query a few times:
# the respawned entry may still be coming up on the first attempt.
send "aimem CRASH x" || true
sleep 2
n0=$(grep -oF 'aimem: blue' "$log" | wc -l)
for i in 1 2 3 4 5; do
    send "aimem color" || true
    n1=$(grep -oF 'aimem: blue' "$log" | wc -l)
    [ "$n1" -gt "$n0" ] && break || true
    sleep 1
done

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

grep -qF "denied (stub capability)" "$log" \
    && ok "stub capability denied with message" || bad "denial message missing"
grep -qF "= 0x0000000000000001" "$log" \
    && ok "g_cap_denied incremented to 1" || bad "denied counter mismatch"
grep -qF "SYS.INFO [LIVE]" "$log" \
    && ok "live capability still executes" || bad "live cap output missing"
grep -qF "aimem: pid=" "$log" \
    && ok "aimem status prints pid" || bad "aimem pid line missing"
grep -qF "aimem: stored" "$log" \
    && ok "aimem store acknowledged" || bad "aimem store line missing"
grep -qF "aimem: blue" "$log" \
    && ok "aimem query round-trip" || bad "aimem query mismatch"
grep -qF "aimem: not found" "$log" \
    && ok "aimem miss reported cleanly" || bad "aimem miss line missing"
n=$(grep -oF 'AISVC: aimem pid=' "$log" | wc -l)
[ "$n" -ge 2 ] \
    && ok "aimem respawned after crash (pid lines=$n)" || bad "aimem respawn missing (lines=$n)"
c=$(grep -oF 'aimem: blue' "$log" | wc -l)
[ "$c" -ge 2 ] \
    && ok "table survived crash (post-crash query answered)" || bad "post-crash query failed (count=$c)"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (cap permission gate + aimem service + crash respawn #142)"
    exit 0
fi
echo "--- aisvc log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
