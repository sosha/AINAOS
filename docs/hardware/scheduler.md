# Scheduler and context switch (AINAOS)

Issue #24 [P2-05]. Status: implemented and tested under QEMU.

## Model

Cooperative, round-robin kernel threads on a single core. A task runs until it
calls `task_yield` (or `task_sleep`, which yields). The IRQ handler does **not**
preempt (issue #96): it re-arms the timer, counts the tick and wakes sleepers,
then returns to the interrupted instruction.

- **Task 0** is `main` / the idle task. It is `RUNNING` at boot, becomes `IDLE`
  after its first yield, and is the fallback when nothing else is `READY`.
- **Tasks 1..7** are created with `task_create(entry, stack_top)`.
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

## TCB layout (160 bytes, 16-byte aligned)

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

`elr_el1`/`spsr_el1`/`ttbr0_el1`/`tpidr_el0` are used by the EL0 path
(`task_create_user`, see `docs/hardware/el0.md`); the cooperative kernel-thread
switch itself only needs the callee-saved registers and `x30`.

## API

| Function | Signature | Description |
|---|---|---|
| `sched_init` | `()` | Zero the TCB array, make task 0 `RUNNING` |
| `task_create` | `(x0=entry, x1=stack_top) -> x0=id` | Create a `READY` task, or 0 on failure |
| `task_create_user` | `(x0=entry, x1=kernel_stack_top, x2=user_stack_top) -> x0=id` | Create a `READY` EL0 task with its own `TTBR0` (issue #51) |
| `task_yield` | `()` | Save current, round-robin to the next `READY` task |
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

`task_yield` scans from `(current+1) % MAX_TASKS` for the first `READY` task.
If none exists and the caller is not task 0, it switches to task 0 so a blocked
task actually stops running. `found_ready` recomputes the TCB from the selected
id, so the idle fallback does not resume whatever TCB the scan happened to stop
on.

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
- `PLAN.md` §3.6, §4 Phase 2 task 5
