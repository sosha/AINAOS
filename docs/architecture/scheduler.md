# Scheduler and context switch (AINAOS)

Issue #24 [P2-05], extended for #169. Status: fixed-priority scheduling and
EL0 timer preemption are implemented; kernel execution remains cooperative.

## Model

Tasks use four fixed priorities (background 0, normal 1, interactive 2,
highest 3). `task_yield` picks the highest-priority READY task and rotates
through equal-priority tasks. The generic timer runs at 100 Hz, giving each
task a configurable quantum in 10 ms ticks (default 20 ms). When an EL0 task's
quantum expires, or a higher-priority task becomes READY, the IRQ handler
saves the complete integer and NEON context on that task's kernel stack and
switches through `task_yield`. On resumption, the handler restores the frame
and returns with `eret` to the interrupted user instruction.

Kernel EL1 code stays cooperative. Timer IRQs wake sleepers and account time
while kernel code runs, but do not switch tasks until the kernel yields or
returns to EL0. This avoids preempting shared kernel and driver operations
before their critical sections are ready for task-level concurrency.

- **Task 0** is `main` / the idle task. It is `RUNNING` at boot, becomes `IDLE`
  after its first yield, and is the fallback when nothing else is `READY`.
- **Tasks 1..7** are created with `task_create(entry, stack_top)`.
- `task_create_user` defaults to interactive priority; the LLM daemon is
  raised to highest priority and the memory service runs at background
  priority. Kernel tasks default to normal.
- Each task has a configured base priority and an effective priority. A
  contended mutex donates its strongest waiter's effective priority to the
  owner. Effective priority is recomputed across the owner's held mutexes and
  returns to the configured base when donations end. The bounded PI registry
  tracks 32 mutexes; nested wait-for chains are not propagated yet.
- Context is switched with a `ret`-based coroutine switch: `task_yield` saves
  the current task's callee-saved registers and resume point, then restores the
  next task's and `ret`s to its saved `x30`.

## Task states

| Value | State | Meaning |
|---|---|---|
| 0 | `UNUSED` | Empty slot |
| 1 | `RUNNING` | Currently executing |
| 2 | `READY` | Runnable, waiting for a turn |
| 3 | `IDLE` | Task 0 parked (not round-robin scheduled) |
| 4 | `EXITED` | Finished via `task_exit` |
| 5 | `SLEEPING` | Blocked until `wake_ns` (see below) |

## TCB layout (688 bytes, 16-byte aligned)

| Offset | Size | Field |
|---|---|---|
| +0 | 80 | `x19`–`x28` (10 × 8) |
| +80 | 8 | `x29` (frame pointer) |
| +88 | 8 | `x30` (resume point) |
| +96 | 8 | `sp` |
| +104 | 8 | `elr_el1` |
| +112 | 8 | `spsr_el1` |
| +120 | 8 | `ttbr0_el1` |
| +128 | 8 | `tpidr_el0` |
| +136 | 4 | `task_id` |
| +140 | 4 | `state` |
| +144 | 8 | `stack_top` |
| +152 | 8 | `wake_ns` (absolute `timer_uptime_ns` deadline) |
| +160 | 512 | Q0–Q31, saved by context switches |
| +672 | 4 | `fpsr` |
| +676 | 4 | `fpcr` |
| +680 | 4 | parent task id |
| +684 | 4 | exit status |

Priority, quantum, elapsed ticks, and each task's saved DAIF state live in
side tables so the TCB layout used by the process/syscall code stays stable.
New task and idle contexts start with IRQs enabled so timer wakeups and
sleeping synchronization waiters can make progress.

`elr_el1`/`spsr_el1`/`ttbr0_el1`/`tpidr_el0` are used by the EL0 path
(`task_create_user`, see `docs/hardware/el0.md`); the cooperative kernel-thread
switch itself only needs the callee-saved registers and `x30`.

## API

| Function | Signature | Description |
|---|---|---|
| `sched_init` | `()` | Zero the TCB array, make task 0 `RUNNING` |
| `task_create` | `(x0=entry, x1=stack_top) -> x0=id` | Create a `READY` task, or 0 on failure |
| `task_create_user` | `(x0=entry, x1=kernel_stack_top, x2=user_stack_top) -> x0=id` | Create a `READY` EL0 task with its own `TTBR0` (issue #51) |
| `task_yield` | `()` | Save current and select the highest-priority READY task |
| `task_set_priority` | `(x0=id, x1=0..3)` | Set background, normal, interactive, or highest priority |
| `mutex_lock` / `mutex_unlock` | `(x0=mutex address)` | Acquire/release an owner-tracked mutex with priority donation |
| `task_set_timeslice_ms` | `(x0=id, x1=10..1000)` | Set quantum, rounded up to 10 ms timer ticks |
| `task_sleep` | `(x0=ms)` | Block for **at least** `ms`, then yield |
| `task_exit` | `(x0=id)` | Mark a task `EXITED`, yield away |
| `sched_wake` | `()` | IRQ hook: `SLEEPING → READY` when `wake_ns <= now` |
| `task_dump` | `()` | Print the task table |
| `task_state_name` | `(w0=state) -> x0` | State name string |

## Sleep / wake

`task_sleep(ms)` stores an **absolute nanosecond** deadline,
`wake_ns = timer_uptime_ns() + ms * 1e6`, marks the task `SLEEPING`, then
yields. On every 100 Hz tick the IRQ handler calls `sched_wake`, which moves any
sleeper whose deadline has passed to `READY`.

Using an absolute nanosecond deadline (rather than a raw tick count) guarantees
the task never wakes early. The wake granularity is one tick (10 ms), so the
actual sleep is `ms` rounded up to the next tick — e.g. `task_sleep(50)` runs
for 50–60 ms. A raw-tick implementation could wake up to one tick *early*
(observed: a 50 ms sleep returning in ~40 ms), which is why the deadline is in
nanoseconds.

If no task is `READY` when a task blocks, `task_yield` falls back to task 0,
whose idle loop is `bl task_yield; wfi`. The sleeper is woken by the timer IRQ
and dispatched on the next pass through the idle loop.

## Idle fallback and task 0

The scheduler scans from the task after the current one and chooses the
highest-priority READY task; scan order rotates equal-priority tasks. The
current task is considered last after a handoff, so it keeps the CPU when only
lower-priority work is ready. If the caller blocks and no task is ready, task
0 or the per-CPU idle context runs.

## task_dump output

```
Tasks (id state sp top used):
task 1 READY sp=0x000000004008D000 top=0x000000004008D000 used=0x0
task 2 RUNNING sp=0x000000004008DF90 top=0x000000004008E000 used=0x70
```

`used = stack_top - sp` is the high-water mark of the current frame, not a
lifetime peak (there is no stack painting yet).

## User tasks (EL0)

A user task is the same TCB with two extra pieces of state: `ttbr0` points at a
per-task level-1 table that maps the task's 2 MB slab at the fixed user window,
and `x19` holds the user stack top for the first switch. The resume point is
`user_trampoline`, which moves `x19` into `SP_EL0`, clears it and `eret`s to
`entry` at EL0. Syscalls and EL0 faults are handled by `kernel/el0.S`; the
details, ABI and acceptance log are in `docs/hardware/el0.md`.

`task_yield` writes `TTBR0_EL1` and flushes (`tlbi vmalle1`) only when the
selected task's table differs from the current one.

User threads are separate schedulable TCBs that share the creator's TTBR0 and
process-group ID. See `docs/hardware/threads.md` for the create/join ABI and
current limits.

## Acceptance tests

`tests/unit/test_sched.sh` checks priority donation and restoration during
mutex contention, plus timer preemption with a CPU-bound background EL0 task
and a delayed highest-priority EL0 task. The latter must exit after timer wake
while the background task is still running.

## Testing

`tests/unit/test_sched.sh` (part of `make test`) checks two things:

1. **Normal image:** tasks 1 and 2 alternate visibly (`T1`/`T2` counters).
2. **`-DCORE_SELFTEST` image:** two stress tasks each hold distinct sentinels
   in `x19`–`x28` across 500 cooperative switches, verify `timer_uptime_ns` is
   monotonic across switches, sleep 50 ms and check the elapsed time, then print
   the task table. Acceptance is `SCHED-SELFTEST: PASS`.

## References

- `kernel/sched/sched.S` — implementation
- `kernel/el0.S`, `kernel/syscall.S`, `user/el0test.S` — EL0 path and test
- `kernel/irq/irq.S` — `sched_wake` call site
- `hal/timer_hal.S` — `timer_uptime_ns`, tick
- `docs/archive/PLAN-2026-11-28.md` §3.6, §4 Phase 2 task 5
