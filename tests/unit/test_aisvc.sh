#!/bin/bash
# Unit test: isolated AI services (#142).
#
<<<<<<< HEAD
# 1. Permission gate (#142): `captest` invokes cap_invoke per caller
#    class — SYS.INFO runs as shell+daemon (ALLOW_ALL), APP.DEMO as
#    daemon is denied (-EPERM, NO_DAEMON policy), counted in
#    g_cap_denied. Retired stub caps (CAM.OPEN) are now unknown ids,
#    and a LIVE entry (SYS.INFO) still runs from the shell.
=======
# 1. Permission gate: `cap CAM.OPEN` is a STUB entry -> cap_invoke
#    denies it (-EPERM), counts it (g_cap_denied), and the shell
#    prints the denial message. A LIVE entry (SYS.INFO) still runs.
>>>>>>> origin/wt/ai142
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
<<<<<<< HEAD
        sleep 0.01
        cmd=${cmd#?}
    done
    printf '\r' >&4
    for i in $(seq 1 500); do
=======
        sleep 0.005
        cmd=${cmd#?}
    done
    printf '\r' >&4
    for i in $(seq 1 200); do
>>>>>>> origin/wt/ai142
        p=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
        if [ "$p" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

<<<<<<< HEAD
wait_for 'AINAOS> ' 100 || true

send "debug on" || true
send "captest" || true
=======
wait_for 'AISVC: aimem pid=' 300 && ok "supervisor spawned aimem" || bad "aimem spawn line missing"
wait_for 'AINAOS> ' 100 || true

send "debug on" || true
>>>>>>> origin/wt/ai142
send "cap CAM.OPEN" || true
send "cap SYS.INFO" || true
send "peek $denied_addr" || true
send "aimem" || true
send "aimem color blue" || true
send "aimem color" || true
send "aimem missing" || true
<<<<<<< HEAD
# SYS_AI_START authorization probe (#142): the EL0 aimem service
# (pid != 1) attempts SYS_AI_START on key AISTART; the kernel must
# return -EPERM and memsvc stores the DENIED verdict as the value.
send "aimem AISTART x" || true
send "aimem AISTART" || true
=======
>>>>>>> origin/wt/ai142
# Crash the EL0 memory service; supervisor must respawn it and the
# SHM-resident table must still answer. Retry the query a few times:
# the respawned entry may still be coming up on the first attempt.
send "aimem CRASH x" || true
sleep 2
<<<<<<< HEAD
n0=$(grep -oF 'blue' "$log" | wc -l | tr -d ' ')
for i in 1 2 3 4 5; do
    send "aimem color" || true
    n1=$(grep -oF 'blue' "$log" | wc -l | tr -d ' ')
=======
n0=$(grep -oF 'aimem: blue' "$log" | wc -l)
for i in 1 2 3 4 5; do
    send "aimem color" || true
    n1=$(grep -oF 'aimem: blue' "$log" | wc -l)
>>>>>>> origin/wt/ai142
    [ "$n1" -gt "$n0" ] && break || true
    sleep 1
done

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

<<<<<<< HEAD
grep -qF "captest: PASS" "$log" \
    && ok "captest permission selftest passes" || bad "captest PASS missing"
grep -qF "cap: unknown id" "$log" \
    && ok "retired stub cap is unknown id" || bad "unknown-id message missing"
grep -qF "= 0x0000000000000001" "$log" \
    && ok "g_cap_denied incremented to 1 (daemon APP.DEMO denial)" || bad "denied counter mismatch"
grep -qF "SYS.INFO [LIVE]" "$log" \
    && ok "live capability still executes" || bad "live cap output missing"
grep -qF "aimem pid" "$log" \
    && ok "aimem status prints pid" || bad "aimem pid line missing"
grep -qF "aimem stored" "$log" \
    && ok "aimem store acknowledged" || bad "aimem store line missing"
grep -qF "blue" "$log" \
    && ok "aimem query round-trip" || bad "aimem query mismatch"
grep -qF "aimem not found" "$log" \
    && ok "aimem miss reported cleanly" || bad "aimem miss line missing"
grep -qF "DENIED" "$log" \
    && ok "SYS_AI_START denied to non-PID1 EL0 service" || bad "AI_START denial verdict missing"
n=$(grep -oF 'aimem pid' "$log" | wc -l)
[ "$n" -ge 1 ] \
    && ok "aimem status available (pid lines=$n)" || bad "aimem pid line missing"
c=$(grep -oF 'blue' "$log" | wc -l | tr -d ' ')
=======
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
>>>>>>> origin/wt/ai142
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
