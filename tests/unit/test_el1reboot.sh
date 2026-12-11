#!/bin/bash
# Unit test: EL1 shell reboot/poweroff PSCI conduit (#48).
#
# kernel/shell/shell.S do_reboot/do_poweroff used a hardcoded
# `hvc #0`; the MT6795 stock DTB advertises PSCI method = "smc", so
# on the phone those commands would trap. They now select the
# conduit like smp.S/syscall.S (SMC under UART_MT6795, HVC
# otherwise). The EL0 path (shell -> IPC -> PID 1 -> SYS_REBOOT/
# POWEROFF, already conduit-correct) is covered by
# test_initreboot.sh; this test covers the EL1 shell path: send the
# command, expect the PSCI banner line, and expect QEMU to exit on
# its own (-no-reboot: SYSTEM_RESET ends the VM instead of looping;
# a refused PSCI call would print the fail line and keep running).
#
# The SMC branch cannot execute under QEMU (no EL3); it is
# compile-covered by the PLATFORM=mt6795 build in `make test`.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_el1reboot =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"; [ -n "${qpid:-}" ] && kill "$qpid" 2>/dev/null || true' EXIT

make --no-print-directory PLATFORM=qemu kernshell >/dev/null \
    && ok "kernsell image built" || bad "kernsell build failed"

# run_case <name> <command> <expected-banner>
run_case() {
    local name=$1 cmd=$2 expect=$3
    local log="$tmp/$name.log" fifo="$tmp/$name.fifo" i exited=0
    mkfifo "$fifo"
    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
        -nographic -nic none -no-reboot \
        -kernel build/ainaos.qemu.kshell.elf \
        <"$fifo" >"$log" 2>&1  200>&-&
    qpid=$!
    exec 4<>"$fifo"

    for i in $(seq 1 100); do
        if grep -qF 'AINAOS> ' "$log" 2>/dev/null; then break; fi
        sleep 0.1
    done

    # Send byte-wise (UART FIFO), then Enter.
    local s=$cmd
    while [ -n "$s" ]; do printf '%s' "${s:0:1}" >&4; sleep 0.005; s=${s#?}; done
    printf '\r' >&4

    # A successful PSCI call never returns: QEMU must exit by itself.
    for i in $(seq 1 100); do
        if ! kill -0 "$qpid" 2>/dev/null; then exited=1; break; fi
        sleep 0.1
    done
    wait "$qpid" 2>/dev/null || true
    exec 4>&- 2>/dev/null || true

    if [ "$exited" -eq 1 ]; then
        ok "$name: VM exited on PSCI (no hang, no refusal loop)"
    else
        bad "$name: VM still running 10s after \`$cmd\` (PSCI refused or conduit wrong)"
        kill "$qpid" 2>/dev/null || true
    fi
    qpid=""

    grep -qF "$expect" "$log" \
        && ok "$name: banner '$expect' printed before reset/off" \
        || bad "$name: banner '$expect' missing"

    if grep -qF "$cmd failed" "$log" 2>/dev/null; then
        bad "$name: shell reported PSCI failure"
    fi
}

run_case reboot reboot "reboot: PSCI SYSTEM_RESET"
run_case poweroff poweroff "poweroff: PSCI SYSTEM_OFF"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (EL1 shell reboot/poweroff PSCI conduit #48)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
