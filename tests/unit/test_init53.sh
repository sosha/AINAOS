#!/bin/bash
# Unit test: init as PID 1 — startup and service supervision (issue #53).
#
# Builds the -DINIT_SELFTEST image (make initelf): the kernel boots the
# embedded EL0 init as task 1, and init then runs the full supervision
# sequence against its svc service (user/init/{init,svc,gc}.S):
#
#   svc-a: spawn gc, exit(3)   -> init logs status=3, restarts (#1);
#                                 gc is orphaned -> adopted by PID 1
#   svc-b: EL0 fault           -> kernel kills it (status 139), init
#                                 restarts (#2) [crash restart]
#   svc-c: sleep 5 s           -> init SYS_KILLs it (status 137), init
#                                 restarts (#3) [kill restart]
#   svc-d: exit(0)             -> init drains adopted orphans, PASS
#
# Verifies: PID 1 launch, the mount probe's honest -ENODEV, SYS_EXEC spawns,
# SYS_WAIT reaping with exit statuses, crash/kill restarts, and orphan
# adoption + reaping (no accumulation).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_init53 =="

make --no-print-directory PLATFORM=qemu initelf >/dev/null

fail=0
log=$(mktemp)
trap 'rm -f "$log"' EXIT

# Host-side format check on every nested image in the chain.
for img in build/gc.aina build/svc.aina build/init.aina; do
    if python3 tools/mkainabin.py --verify "$img" >/dev/null 2>&1; then
        echo "  ok: mkainabin --verify accepts $img"
    else
        echo "  FAIL: mkainabin --verify rejected $img"
        fail=1
    fi
done

set +e
timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M -nographic \
    -nic none -kernel build/ainaos.qemu.init.elf </dev/null >"$log" 2>&1 200>&-
set -e

expect() {
    needle="$1"
    label="$2"
    if grep -qF "$needle" "$log"; then
        echo "  ok: $label"
    else
        echo "  FAIL: $label"
        fail=1
    fi
}

expect_re() {
    pattern="$1"
    label="$2"
    if grep -qE "$pattern" "$log"; then
        echo "  ok: $label"
    else
        echo "  FAIL: $label"
        fail=1
    fi
}

expect "EXEC: loaded task 1" "kernel launched init as PID 1"
expect "INIT: pid 1 online" "init verified it runs as PID 1"
expect "INIT: mount deferred" "mount probe reports ENODEV until the FS syscall surface lands"
expect "INIT: /init.conf unavailable" "init.conf open reports unavailable on QEMU (no ainafs.S) and init continues"
expect "SVC: start argv0=svc-a" "init spawned svc-a via SYS_EXEC"
expect "SVC: spawned gc pid=" "svc-a spawned its grandchild"
expect "GC: start pid=" "grandchild ran"
expect_re 'INIT: svc pid=[0-9]+ exited status=3 restart #1' "clean exit(3) reaped; service restarted (#1)"
expect "SVC: start argv0=svc-b" "svc-b incarnation started"
expect "SVC: mode b crashing now" "svc-b reached its crash point"
expect "EL0: killed task" "kernel killed the faulting service (no panic)"
expect_re 'INIT: svc pid=[0-9]+ exited status=139 restart #2' "fault kill (139) reaped; crashed service restarted (#2)"
expect "SVC: start argv0=svc-c" "svc-c incarnation started"
expect "SVC: mode c sleeping, awaiting kill" "svc-c parked in its long sleep"
expect "INIT: sending kill to svc pid=" "init sent SYS_KILL to the sleeping service"
expect_re 'INIT: svc pid=[0-9]+ exited status=137 restart #3' "kill (137) reaped; killed service restarted (#3)"
expect "SVC: start argv0=svc-d" "svc-d incarnation started"
expect_re 'INIT: svc pid=[0-9]+ exited status=0 restart #4' "clean exit(0) reaped; sequence counted"

orphans=$(grep -cF "INIT: reaped orphan pid=" "$log" || true)
if [ "$orphans" -ge 2 ]; then
    echo "  ok: both orphaned grandchildren adopted by PID 1 and reaped ($orphans)"
else
    echo "  FAIL: expected >= 2 orphan reaps, saw $orphans"
    fail=1
fi

expect "INIT: PASS supervision complete" "supervision sequence completed"

# Ordering: restarts are sequential and PASS is the last INIT line.
line_of() { grep -nE "$1" "$log" | head -1 | cut -d: -f1 || true; }
r1=$(line_of 'restart #1'); r2=$(line_of 'restart #2')
r3=$(line_of 'restart #3'); r4=$(line_of 'restart #4'); rp=$(line_of 'INIT: PASS')
if [ -n "$r1" ] && [ -n "$r2" ] && [ -n "$r3" ] && [ -n "$r4" ] && [ -n "$rp" ] \
   && [ "$r1" -lt "$r2" ] && [ "$r2" -lt "$r3" ] && [ "$r3" -lt "$r4" ] && [ "$r4" -lt "$rp" ]; then
    echo "  ok: restarts #1..#4 fire in order before PASS"
else
    echo "  FAIL: restart/PASS ordering is wrong (r1=$r1 r2=$r2 r3=$r3 r4=$r4 pass=$rp)"
    fail=1
fi

if grep -qF "INIT: svc exec FAILED" "$log"; then
    echo "  FAIL: a SYS_EXEC spawn failed"
    fail=1
fi

if grep -qiE 'undefined instruction|unhandled exception|kernel panic' "$log"; then
    echo "  FAIL: kernel took an unhandled fault"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (PID 1 boot, SYS_EXEC/SYS_WAIT/SYS_KILL supervision, crash+kill restart, orphan adoption/reaping)"
