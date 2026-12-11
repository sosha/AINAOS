#!/bin/bash
# Unit test: Kernel prerequisites for Background LLM + Slab-Metro GUI (#112, #118).
#
# Runs `make prereqelf` under QEMU virt (-m 512M) verifying in one run:
#   - 12-task spawn+exit reaping (> MAX_TASKS=8, #112)
#   - Concurrent EL0 NEON/SIMD q0-q3 context preservation across yields (#118.1)
#   - >2 MB private slab (+6 MB write via sys_write, #118.2)
#   - Shared SHM + blocking IPC send/recv between daemon & client (#118.2/#118.3)
#   - SYS_FB_INFO + EL0 pixel write + SYS_FB_FLUSH + nonblock SYS_INPUT_READ (#118.3)
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_prereqs =="
make --no-print-directory PLATFORM=qemu prereqelf >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

set +e
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.prereq.elf \
    </dev/null >"$log" 2>&1 200>&-
set -e

fail=0
expect() {
    local pat=$1 desc=$2
    if grep -qF "$pat" "$log"; then
        echo "  ok: $desc"
    else
        echo "  FAIL: missing '$pat' ($desc)"
        fail=1
    fi
}

expect "PREREQ: reap 12 tasks OK"    "12-task TCB/stack/slab reap (#112)"
expect "PREREQ: NEON-DAEMON ok"      "background NEON q0-q3 preserved"
expect "PREREQ: NEON-CLIENT ok"      "foreground NEON q0-q3 preserved"
expect "BIG:OK"                      ">2 MB private slab +6 MB write validated"
expect "PREREQ: IPC+SHM ok"          "blocking IPC mailbox + shared SHM"
expect "PREREQ: FB+FLUSH ok"         "EL0 SYS_FB_INFO + pixel write + SYS_FB_FLUSH"
expect "PREREQ-SELFTEST: PASS"       "all #112/#118 prerequisites passed cleanly"

if grep -qF "AINAOS PANIC" "$log"; then
    echo "  FAIL: kernel panicked"
    fail=1
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (reap, NEON ctx, >2MB slab, IPC/SHM, FB/input syscalls)"
    exit 0
fi

cat "$log"
echo "RESULT: FAIL"
exit 1
