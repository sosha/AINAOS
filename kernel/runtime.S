// kernel/runtime.S — Portable system runtime loop (decoupled from shell.S, #354).
//
// Replaces shell.S's role as GUI event loop / touch poller / window ticker:
//   Each iteration:
//     1. Poll touch_ops (if bound in g_board_desc)
//     2. Drain input_core SPSC ring via ainaui_input_pump
//     3. Run optional background tick callback (e.g. active screen / window reap)
//     4. Yield safely with DAIF.I cleared via sched_yield_safe()
//
// Normal (diag=0) boot runs cleanly without kernel/shell_debug/ ever executing.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/board_desc.inc"
.include "include/ops.inc"

.section .bss
BSS_U64 g_rt_board_desc
BSS_U64 g_rt_tick_cb
BSS_U32 g_rt_stop_flag

.section .text

// runtime_init(x0 = const struct board_desc *, x1 = optional_tick_cb)
FUNC_BEGIN runtime_init
    ADR_ABS x9, g_rt_board_desc
    str x0, [x9]
    ADR_ABS x9, g_rt_tick_cb
    str x1, [x9]
    ADR_ABS x9, g_rt_stop_flag
    str wzr, [x9]
    ret
FUNC_END runtime_init

// runtime_request_stop() — allows clean shutdown or bounded test loops
FUNC_BEGIN runtime_request_stop
    ADR_ABS x9, g_rt_stop_flag
    mov w10, #1
    str w10, [x9]
    ret
FUNC_END runtime_request_stop

// runtime_step(w0 = max_events) -> w0 = events processed
FUNC_BEGIN runtime_step
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0                      // max_events

    // 1. Poll touch_ops if bound
    ADR_ABS x9, g_rt_board_desc
    ldr x10, [x9]
    cbz x10, 1f
    ldr x11, [x10, #BD_OFF_TOUCH_OPS_U64]
    cbz x11, 1f
    ldr x12, [x11, #TOUCH_OPS_POLL]
    cbz x12, 1f
    blr x12
1:
    // 2. Drain SPSC input ring via input_router
    mov w0, w19
    bl ainaui_input_pump
    mov w20, w0                      // processed count

    // 3. Optional tick callback
    ADR_ABS x9, g_rt_tick_cb
    ldr x10, [x9]
    cbz x10, 2f
    blr x10
2:
    // 4. Safe yield (ensures DAIF.I = 0)
    bl sched_yield_safe

    mov w0, w20
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END runtime_step

// runtime_run_n(w0 = max_iters, w1 = max_events_per_iter) -> w0 = total events
// Useful for bounded QEMU integration tests and cooperative host loops.
FUNC_BEGIN runtime_run_n
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov w19, w0                      // iters left
    mov w20, w1                      // max_events
    mov w21, #0                      // total events
1:
    cbz w19, 2f
    ADR_ABS x9, g_rt_stop_flag
    ldr w10, [x9]
    cbnz w10, 2f
    mov w0, w20
    bl runtime_step
    add w21, w21, w0
    sub w19, w19, #1
    b 1b
2:
    mov w0, w21
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END runtime_run_n
