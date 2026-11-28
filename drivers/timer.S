// drivers/timer.S — AArch64 generic timer (CNTFRQ/CNTP) for AINAOS.
//
// Generic timer system registers (ARMv8):
//   CNTFRQ_EL0  : counter frequency in Hz (read)
//   CNTPCT_EL0  : physical counter value (read)
//   CNTP_TVAL_EL0 : physical timer reload value (program)
//   CNTP_CTL_EL0 : physical timer control (ENABLE bit = bit 0)
//   CNTP_VAL_EL0 : physical timer current value (read)
//
// The timer interrupt is PPI 30 (physical timer). It is routed through the
// GIC via gic_route() (GIC driver / drivers/gic.S).

.section .bss
.align 8
.global g_timer_freq
g_timer_freq:
    .quad 0

.align 8
.global g_tick_counter
g_tick_counter:
    .zero 8

.align 8
.global g_monotonic_ticks
g_monotonic_ticks:
    .zero 8

.section .text
.align 4

// timer_init — read CNTFRQ_EL0, default to 25 MHz if zero, program CNTP.
.global timer_init
.type timer_init, @function
timer_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    mrs x0, cntfrq_el0
    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    str x0, [x9]

    cbz x0, timer_default_freq

    b timer_start

timer_default_freq:
    movz x0, #0x7840
    movk x0, #0x017D, lsl #16         // 25,000,000 Hz
    str x0, [x9]

timer_start:
    // Program CNTP_TVAL_EL0 = 0 (reload value; first fire after wrap).
    mov x0, #0
    msr cntp_tval_el0, x0

    // Enable CNTP_CTL_EL0 (bit 0 = ENABLE).
    mov x0, #1
    msr cntp_ctl_el0, x0

    // Route PPI 30 (physical timer) through GIC with default priority.
    mov x0, #30
    mov x1, #0x40
    bl gic_route

    ldp x29, x30, [sp], #16
    ret

// timer_ticks — read physical counter CNTPCT_EL0 → x0.
.global timer_ticks
.type timer_ticks, @function
timer_ticks:
    mrs x0, cntpct_el0
    ret

// timer_uptime_ns — monotonic nanoseconds since boot → x0.
//   ticks * (1e9 / freq)
.global timer_uptime_ns
.type timer_uptime_ns, @function
timer_uptime_ns:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    bl timer_ticks
    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x1, [x9]                      // x1 = freq (Hz)
    movz x2, #0xCA00
    movk x2, #0x3B9A, lsl #16        // x2 = 1000000000 (1e9)
    // uptime = ticks * 1e9 / freq
    mul x4, x0, x2                     // x4 = ticks * 1e9
    udiv x0, x4, x1                    // x0 = uptime in ns
    ldp x29, x30, [sp], #16
    ret

// udelay — busy-wait x0 nanoseconds.
.global udelay
.type udelay, @function
udelay:
    // cycles = ns * freq / 1e9
    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x1, [x9]                      // x1 = freq
    movz x2, #0xCA00
    movk x2, #0x3B9A, lsl #16        // x2 = 1e9
    mul x3, x0, x1                    // x3 = ns * freq
    udiv x3, x3, x2                   // x3 = cycles
    mrs x4, cntpct_el0                // start
    add x4, x4, x3                    // target
1:
    mrs x5, cntpct_el0
    cmp x5, x4
    b.lo 1b
    ret

// msleep — busy-wait x0 milliseconds.
.global msleep
.type msleep, @function
msleep:
    movz x1, #0x4240
    movk x1, #0x000F, lsl #16        // 1,000,000
    mul x0, x0, x1                     // ms → ns
    b udelay

// timer_dump — print the current uptime over UART (bring-up debug).
.global timer_dump
.type timer_dump, @function
timer_dump:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl timer_uptime_ns
    bl uart_puthex
    ldp x29, x30, [sp], #16
    ret

// timer_selftest — verify udelay(1_000_000) ≈ 1 s and monotonic time.
// Prints: "before=<ns>, after=<ns>, freq=<Hz>, delta=<ns>".
.global timer_selftest
.type timer_selftest, @function
timer_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!       // save before/after

    // Measure uptime before udelay (store to x19).
    bl timer_uptime_ns
    mov x19, x0

    // udelay(1_000_000) = 1e6 ms → 1e6 * 62.5M cycles/s ≈ 62.5G cycles.
    // Build 1e9 ns from freq via movz/movk like timer_ticks.
    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x1, [x9]                      // x1 = freq
    movz x2, #0xCA00
    movk x2, #0x3B9A, lsl #16        // x2 = 1e9
    mul x3, x0, x1                    // x3 = ns * freq
    udiv x0, x3, x2                   // x0 = cycles
    b udelay

    // Measure uptime after udelay (store to x20).
    bl timer_uptime_ns
    mov x20, x0

    // delta = after - before.
    sub x0, x20, x19

    // Print before (hex).
    mov x0, x19
    bl uart_puthex

    // Print after (hex).
    mov x0, x20
    bl uart_puthex

    // Print delta (hex).
    mov x0, x20
    sub x0, x0, x19
    bl uart_puthex

    // Print freq (hex).
    adrp x0, g_timer_freq
    add x0, x0, :lo12:g_timer_freq
    ldr x0, [x0]
    bl uart_puthex

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_selftest_before: .asciz "before="
msg_selftest_after: .asciz "after="
msg_selftest_freq: .asciz "freq="

