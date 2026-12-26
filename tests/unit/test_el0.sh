#!/bin/bash
# Unit test: EL0, the syscall ABI and per-process page tables (#51).
#
# Builds the -DEL0_SELFTEST image, which creates one user task, copies an
# embedded position-independent user program into its 2 MB slab and runs it at
# EL0. The program proves, in order:
#
#   * write(1, ...) reaches the UART from EL0,
#   * getpid() returns a non-zero task id,
#   * time() is monotonic,
#   * write() with a kernel pointer returns -EFAULT,
#   * write() with a pointer past the user window returns -EFAULT,
#   * yield() and sleep() round-trip through the scheduler,
#   * fb_info()/fb_flush() draw a rect from EL0 into the mapped
#     framebuffer and read it back (#56 EL0 draw path),
#   * an EL0 load from kernel memory (0x40080000) raises a lower-EL data abort
#     and the kernel logs ESR/FAR/ELR before killing the task instead of panicking.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_el0 =="

make --no-print-directory PLATFORM=qemu el0elf >/dev/null

fail=0
log=$(mktemp)
trap 'rm -f "$log"' EXIT

set +e
timeout 12 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M -nographic \
    -nic none -kernel build/ainaos.qemu.el0.elf </dev/null >"$log" 2>&1 200>&-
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

expect "EL0: created user task" "user task created"
expect "EL0-USER: hello from EL0" "write() from EL0 reached the UART"
expect "EL0-USER: EFAULT ok" "kernel pointer and out-of-window pointer returned EFAULT"
expect "EL0-USER: yield ok" "yield() returned to the task"
expect "EL0-USER: sleep ok" "sleep() woke the task through the timer"
expect "EL0-USER: swap eviction+in ok" "two-page mmap plus swap-out/swap-in retained both values"
expect "EL0-USER: fb draw ok" "EL0 drew + read back a framebuffer rect (fb_info/fb_flush #56)"
expect "EL0-USER: probing kernel VA 0x40080000" "user program reached the isolation probe"

if grep -Eq 'EL0: killed task 1 ESR=0x0*[0-9A-Fa-f]+ FAR=0x0*40080000 ELR=0x0*[0-9A-Fa-f]+' "$log"; then
    echo "  ok: EL0 kernel-memory probe logged ESR/FAR/ELR and raised a lower-EL data abort"
else
    echo "  FAIL: kernel-memory probe did not report ESR/FAR/ELR for FAR=0x40080000"
    fail=1
fi

if grep -qF "EL0-USER: FAIL" "$log"; then
    echo "  FAIL: user program reported a failure"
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

echo "RESULT: PASS (EL0 syscalls, EFAULT validation, scheduler round-trips, kernel-memory isolation)"
