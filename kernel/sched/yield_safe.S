// kernel/sched/yield_safe.S — Enforces the DAIF.I IRQ-unmasked yield invariant.
//
// Kills the 2026-12-21 el0_fault post-crash hang class permanently:
//   Exception entry masks DAIF.I; calling task_yield while DAIF.I=1 resumes
//   the next EL1 task via `ret` (not `eret`) with interrupts permanently off,
//   hanging the shell/input loop in `wfi`. sched_yield_safe() ALWAYS clears
//   DAIF.I before invoking the scheduler yield function.

.include "include/asm_macros.inc"
.include "include/errno.inc"

.section .bss
BSS_U64 g_sched_yield_fn
BSS_U32 g_sched_safe_yield_count

.section .text

// sched_bind_yield(x0 = yield_fn)
FUNC_BEGIN sched_bind_yield
    ADR_ABS x9, g_sched_yield_fn
    str x0, [x9]
    ret
FUNC_END sched_bind_yield

// sched_yield_safe() -> w0 = E_OK / ENODEV
// Always clears DAIF.I (bit 7 = unmask IRQ) before calling yield_fn.
FUNC_BEGIN sched_yield_safe
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    msr daifclr, #2                  // clear I bit (enable IRQs)
    isb

    ADR_ABS x9, g_sched_safe_yield_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]

    ADR_ABS x9, g_sched_yield_fn
    ldr x10, [x9]
    cbz x10, 1f
    blr x10
    mov w0, #E_OK
    b 2f
1:
    mov w0, #ENODEV
2:
    ldp x29, x30, [sp], #16
    ret
FUNC_END sched_yield_safe
