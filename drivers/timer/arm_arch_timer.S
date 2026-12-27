// drivers/timer/arm_arch_timer.S — Portable ARMv8 architectural timer (timer_ops).
// Shared cleanly by QEMU virt, MT6795, and future ARM64 production boards.
// ZERO PLATFORM_* or UART_* #ifdefs!

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.section .bss
BSS_U64 g_arch_timer_freq

.section .data
.balign 8
.global g_arm_arch_timer_ops
.type g_arm_arch_timer_ops, @object
g_arm_arch_timer_ops:
    .quad arm_timer_init
    .quad arm_timer_now_ns
    .quad arm_timer_now_ms
    .quad arm_timer_rearm
.size g_arm_arch_timer_ops, TIMER_OPS_SIZE

.section .text

// arm_timer_init() -> w0 = E_OK
FUNC_BEGIN arm_timer_init
    mrs x0, cntfrq_el0
    ADR_ABS x9, g_arch_timer_freq
    str x0, [x9]
    mov w0, #E_OK
    ret
FUNC_END arm_timer_init

// arm_timer_now_ns() -> x0 = monotonic nanoseconds from CNTPCT_EL0
FUNC_BEGIN arm_timer_now_ns
    mrs x1, cntpct_el0
    ADR_ABS x9, g_arch_timer_freq
    ldr x2, [x9]
    cbnz x2, 1f
    mrs x2, cntfrq_el0
    cbz x2, 2f
1:
    // ns = (cnt / freq) * 1e9 + ((cnt % freq) * 1e9) / freq (avoids u64 overflow)
    udiv x3, x1, x2                  // seconds
    msub x4, x3, x2, x1              // remainder ticks
    LOAD32 x5, 1000000000
    mul x0, x3, x5
    mul x4, x4, x5
    udiv x4, x4, x2
    add x0, x0, x4
    ret
2:
    mov x0, #0
    ret
FUNC_END arm_timer_now_ns

// arm_timer_now_ms() -> x0 = monotonic milliseconds
FUNC_BEGIN arm_timer_now_ms
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl arm_timer_now_ns
    LOAD32 x1, 1000000
    udiv x0, x0, x1
    ldp x29, x30, [sp], #16
    ret
FUNC_END arm_timer_now_ms

// arm_timer_rearm(x0 = delta_ms) -> w0 = E_OK
FUNC_BEGIN arm_timer_rearm
    ADR_ABS x9, g_arch_timer_freq
    ldr x1, [x9]
    cbnz x1, 1f
    mrs x1, cntfrq_el0
1:
    mul x2, x0, x1
    mov x3, #1000
    udiv x2, x2, x3
    msr cntp_tval_el0, x2
    mov x4, #1                       // ENABLE=1, IMASK=0
    msr cntp_ctl_el0, x4
    isb
    mov w0, #E_OK
    ret
FUNC_END arm_timer_rearm
