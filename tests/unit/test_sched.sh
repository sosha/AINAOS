#!/bin/bash
# Unit test: cooperative round-robin scheduling (regression test for issue #93).
#
# Boots the QEMU payload and checks that task 1 and task 2 both run and
# alternate. A 64-bit read of the 32-bit TCB_TASK_ID field once pulled in the
# adjacent state bits, so task_yield always took the "no switch" path and no
# T1/T2 output appeared. A missing wrap-around scan shows up as a single T1
# followed by an endless run of T2.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_sched_yield =="

# Force the QEMU flavor even when the outer `make test` used PLATFORM=mt6795.
make --no-print-directory PLATFORM=qemu build >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT

set +e
timeout 3 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -display none -serial stdio -nic none \
    -kernel build/ainaos.qemu.elf >"$log" 2>&1
set -e

t1=$(grep -o 'T1 ' "$log" | wc -l)
t2=$(grep -o 'T2 ' "$log" | wc -l)

# Both tasks must get a fair share: >10 each rules out "never switches" (0/0)
# and "no wrap-around" (T1 runs once, then T2 forever).
if [ "$t1" -gt 10 ] && [ "$t2" -gt 10 ]; then
    echo "RESULT: PASS (T1=$t1 T2=$t2, tasks alternate)"
    exit 0
fi

echo "RESULT: FAIL (T1=$t1 T2=$t2; scheduler did not round-robin)"
exit 1
