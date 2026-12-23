#!/bin/bash
# Unit test: multicore scheduler / load balancing (#182).
#
# Builds the -DSMP_SCHED image and boots QEMU virt with -smp 4. The image
# brings the three secondaries online via PSCI CPU_ON, creates four CPU-bound
# kernel tasks (the scheduler's least-loaded placement spreads them over CPUs
# 0..3), releases the parked secondaries and lets each core run one worker.
#
# Each worker spins in a tight cooperative loop (never yields) and reports its
# task id, the CPU it is actually running on, its iteration count, and the
# cross-core IPI counter. All four workers making progress is proof of true
# concurrency: on one core the first CPU-bound worker would spin forever and
# the other three would never run.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_smp_sched =="
fail=0

make --no-print-directory PLATFORM=qemu smpschedelf >/dev/null

log=$(mktemp)
trap 'rm -f "$log"' EXIT
set +e
timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -smp 4 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.smpsched.elf \
    </dev/null >"$log" 2>&1 200>&-
set -e

if grep -qF "SMP: started 3 secondary core(s)" "$log"; then
    echo "  ok: all three secondary cores came online"
else
    echo "  FAIL: secondaries did not start"
    fail=1
fi

if grep -qF "SMP-SCHED: created 4 CPU-bound worker tasks" "$log"; then
    echo "  ok: four CPU-bound worker tasks created"
else
    echo "  FAIL: worker tasks were not created"
    fail=1
fi

if grep -qiE 'data abort|undefined instruction|panic|unhandled exception' "$log"; then
    echo "  FAIL: guest took a fault"
    fail=1
fi

# Summarise worker reports: unique task ids, the CPU each task ran on, highest
# iteration count per task, highest IPI count, and whether any task migrated.
summary=$(awk '
    /^SMP-SCHED: task / {
        # SMP-SCHED: task T cpu C iter N ipi I
        t = $3; c = $5; it = $7 + 0; ipi = $9 + 0
        if (!(t in tcpu)) {
            tcpu[t] = c
            ntasks++
        } else if (tcpu[t] != c) {
            moved = 1
        }
        if (!(c in cseen)) {
            cseen[c] = 1
            ncpus++
        }
        if (it > maxi[t]) maxi[t] = it
        if (ipi > maxipi) maxipi = ipi
        lines++
    }
    END {
        miniter = -1
        for (t in maxi) {
            if (miniter < 0 || maxi[t] < miniter) miniter = maxi[t]
        }
        if (miniter < 0) miniter = 0
        printf "%d %d %d %d %d %d %d\n", ntasks, ncpus, miniter, maxipi, moved, lines, (miniter >= 2 ? 1 : 0)
    }
' <(tr -d '\r' < "$log"))

read -r ntasks ncpus miniter maxipi moved lines progressed <<<"$summary"

if [ "$ntasks" -eq 4 ] && [ "$ncpus" -eq 4 ]; then
    echo "  ok: 4 workers on 4 distinct CPUs (reports=$lines)"
else
    echo "  FAIL: expected 4 tasks across 4 CPUs, got tasks=$ntasks cpus=$ncpus reports=$lines"
    fail=1
fi

if [ "$moved" -eq 0 ]; then
    echo "  ok: each worker stayed on its assigned core"
else
    echo "  FAIL: a worker changed CPUs mid-run"
    fail=1
fi

if [ "$progressed" -eq 1 ]; then
    echo "  ok: all workers ran concurrently (min iterations=$miniter)"
else
    echo "  FAIL: not all workers made progress (min iterations=$miniter)"
    fail=1
fi

if [ "$maxipi" -ge 3 ]; then
    echo "  ok: cross-core reschedule IPIs delivered (count=$maxipi)"
else
    echo "  FAIL: reschedule IPIs were not delivered (count=$maxipi)"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "--- last serial log ---"
    tr -d '\r' < "$log" | head -80
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (4 CPU-bound workers on 4 cores, IPIs, no faults)"
