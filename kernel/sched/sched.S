// kernel/sched/sched.S — Minimal cooperative round-robin scheduler.
//
// Phase 2 (issue #24): turn the now-running timer (issue #23) into a scheduler.
// This module owns task control block metadata and the tick that advances
// tasks. It is intentionally minimal: a single current task (the kernel
// scheduler) with an idle task and task_yield().
//
// Tasks are represented by Task Context Blocks (TCB):
//   x19 = task id
//   x20 = sp
//   x21 = entry point (lr for context switch)
//   x22 = state (RUNNING/READY/IDLE/EXITED)

.section .bss
.align 8
.global g_task_count
g_task_count:
    .zero 8

.align 8
.global g_task_ticks
g_task_ticks:
    .zero 8

.section .text
.align 4

// task_yield — switch from current task to the next ready task.
.global task_yield
.type task_yield, @function
task_yield:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // TODO: full TCB walk + context switch (Phase 3/4). For now, no-op
    // yield — the scheduler is single-task (kernel idle) until task_create
    // and context switching land.
    adrp x0, g_task_ticks
    add x0, x0, :lo12:g_task_ticks
    ldr x0, [x0]
    add x0, x0, #1
    str x0, [x0]

    ldp x29, x30, [sp], #16
    ret

// task_set_tick — record the current tick count into the task state.
.global task_set_tick
.type task_set_tick, @function
task_set_tick:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x0, g_task_ticks
    add x0, x0, :lo12:g_task_ticks
    ldr x1, [x0]
    str x1, [x0, #8]
    ldp x29, x30, [sp], #16
    ret
