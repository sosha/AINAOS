// hal/timer_hal.S — AArch64 generic timer (CNTFRQ/CNTP) for AINAOS (Phase 2, ex hal/timer_hal.S).
//
// Generic timer system registers (ARMv8):
//   CNTFRQ_EL0  : counter frequency in Hz (read)
//   CNTPCT_EL0  : physical counter value (read)
//   CNTP_TVAL_EL0 : physical timer reload value (relative; unused here)
//   CNTP_CVAL_EL0 : physical timer absolute compare value (programmed)
//   CNTP_CTL_EL0 : physical timer control (ENABLE bit = bit 0)
//   CNTP_VAL_EL0 : physical timer current value (read)
//
// The timer interrupt is PPI 30 (physical timer, architectural). It is
// routed through the GIC via gic_route() (hal/gic_hal.S) using the INTID
// published in g_board_timer_ppi by board_irq_init (Phase 2 — no literal
// at the route site, mirroring the UART g_uart_irq pattern). The IRQ handler
// (kernel/irq/irq.S) calls timer_rearm() and timer_tick() on each tick.
//
// Units (issue #23): udelay() takes MICROseconds, msleep() takes
// MILLIseconds. This matches the usual Linux naming and makes
// udelay(1000000) exactly one second.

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
// Next absolute compare value (CNTP_CVAL). Accumulated by timer_rearm so
// handler latency does not stretch the tick period (issue #23).
g_timer_next_cmp:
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
    bl timer_rearm

    // Enable CNTP_CTL_EL0 (bit 0 = ENABLE).
    mov x0, #1
    msr cntp_ctl_el0, x0

    // Route the board timer PPI (physical timer, 30) through the GIC
    // with default priority; INTID comes from board_irq_init's table.
    adrp x0, g_board_timer_ppi
    add x0, x0, :lo12:g_board_timer_ppi
    ldr w0, [x0]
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

// timer_tick — count one periodic tick. Called from the IRQ handler.
// Separate from timer_rearm so the timekeeping state has a single writer.
.global timer_tick
.type timer_tick, @function
timer_tick:
    adrp x9, g_tick_counter
    add x9, x9, :lo12:g_tick_counter
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    ret

// timer_tick_count → x0 = ticks since boot (100 Hz).
.global timer_tick_count
.type timer_tick_count, @function
timer_tick_count:
    adrp x9, g_tick_counter
    add x9, x9, :lo12:g_tick_counter
    ldr x0, [x9]
    ret

// timer_uptime_ns — monotonic nanoseconds since boot → x0.
//   ns = (ticks / freq) * 1e9 + ((ticks % freq) * 1e9) / freq
// The split form avoids the 64-bit overflow of ticks * 1e9, which would wrap
// after ~295 s at 62.5 MHz. (ticks % freq) < freq <= 1 GHz, so the remainder
// product stays below 1e18.
.global timer_uptime_ns
.type timer_uptime_ns, @function
timer_uptime_ns:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    bl timer_ticks                   // x0 = ticks
    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x1, [x9]                     // x1 = freq (Hz)
    udiv x2, x0, x1                  // x2 = ticks / freq (whole seconds)
    msub x3, x2, x1, x0              // x3 = ticks % freq
    movz x4, #0xCA00
    movk x4, #0x3B9A, lsl #16        // x4 = 1,000,000,000
    mul x2, x2, x4                   // seconds * 1e9
    mul x3, x3, x4                   // remainder * 1e9
    udiv x3, x3, x1                  // / freq
    add x0, x2, x3
    ldp x29, x30, [sp], #16
    ret

// timer_uptime_ms — monotonic milliseconds since boot → x0.
.global timer_uptime_ms
.type timer_uptime_ms, @function
timer_uptime_ms:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl timer_uptime_ns
    movz x1, #0x4240
    movk x1, #0x000F, lsl #16        // 1,000,000
    udiv x0, x0, x1
    ldp x29, x30, [sp], #16
    ret

// udelay — busy-wait x0 MICROseconds.
.global udelay
.type udelay, @function
udelay:
    // cycles = us * freq / 1e6
    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x1, [x9]                      // x1 = freq
    movz x2, #0x4240
    movk x2, #0x000F, lsl #16        // x2 = 1,000,000
    mul x3, x0, x1                    // x3 = us * freq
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
    movz x1, #0x03E8                 // 1000
    mul x0, x0, x1                   // ms -> us
    b udelay

// timer_rearm — program the next periodic tick using CNTP_CVAL (absolute).
//
// The generic timer is level-sensitive: once it fires, the condition stays
// asserted until a future compare value is programmed. Reloading TVAL here
// (relative to the current counter) would add the IRQ entry/handler latency to
// every period, so a 100 Hz tick would actually run ~4% slow. Instead we keep
// an accumulated absolute deadline in g_timer_next_cmp and add exactly one
// period each time. That locks the average tick rate to CNTFRQ regardless of
// handler latency (issue #23).
//
// If we are a full period late (e.g. IRQs were masked), resync to now+period
// rather than trying to catch up, which avoids an IRQ storm after a long mask.
.global timer_rearm
.type timer_rearm, @function
timer_rearm:
    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x1, [x9]                      // x1 = freq (Hz)
    cbz x1, 1f
    mov x2, #100                     // TIMER_HZ = 100 Hz
    udiv x3, x1, x2                  // period = freq / 100

    adrp x9, g_timer_next_cmp
    add x9, x9, :lo12:g_timer_next_cmp
    ldr x4, [x9]                     // x4 = next deadline
    add x4, x4, x3                   // next += period
    mrs x5, cntpct_el0               // now
    cmp x4, x5
    b.hi 2f
    add x4, x5, x3                   // late: resync to now + period
2:
    str x4, [x9]
    msr cntp_cval_el0, x4
    ret
1:
    mov x4, #0
    msr cntp_cval_el0, x4
    ret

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

// timer_selftest — prove udelay(1,000,000 us) ≈ 1 s.
// Prints: "TIMER-SELFTEST: udelay delta_ns=0x... freq=0x...".
// IRQs need not be enabled: this measures the physical counter only.
.global timer_selftest
.type timer_selftest, @function
timer_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    bl timer_uptime_ns
    mov x19, x0

    movz x0, #0x4240
    movk x0, #0x000F, lsl #16        // 1,000,000 us = 1 s
    bl udelay

    bl timer_uptime_ns
    sub x20, x0, x19                 // delta ns

    adr x0, msg_st_udelay
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_st_freq
    bl uart_puts
    adrp x0, g_timer_freq
    add x0, x0, :lo12:g_timer_freq
    ldr x0, [x0]
    bl uart_puthex
    adr x0, msg_nl
    bl uart_puts

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// timer_tick_test — verify g_tick_counter tracks elapsed time.
// Requires IRQs enabled and the timer running. Waits for TIMER_TEST_SECONDS
// (2 s in CI, 600 s under -DTIMER_SOAK) in wfi, then prints:
//   "TIMER-SELFTEST: ticks expected=0x... actual=0x..."
// expected = elapsed_cycles * 100 / freq, so sub-second time is included.
.global timer_tick_test
.type timer_tick_test, @function
timer_tick_test:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    adrp x9, g_tick_counter
    add x9, x9, :lo12:g_tick_counter
    ldr x19, [x9]                    // tick0
    mrs x20, cntpct_el0              // pct0

    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x21, [x9]                    // freq
#ifdef TIMER_SOAK
    mov x0, #600
#else
    mov x0, #2
#endif
    mul x21, x21, x0                 // duration cycles
    add x21, x20, x21                // deadline

1:
    wfi
    mrs x22, cntpct_el0
    cmp x22, x21
    b.lo 1b

    adrp x9, g_tick_counter
    add x9, x9, :lo12:g_tick_counter
    ldr x23, [x9]                    // tick1
    sub x23, x23, x19                // actual ticks
    sub x22, x22, x20                // elapsed cycles

    // expected = elapsed_cycles * 100 / freq
    mov x0, x22
    mov x1, #100
    mul x0, x0, x1
    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x1, [x9]
    udiv x24, x0, x1                 // expected ticks

    adr x0, msg_st_ticks
    bl uart_puts
    mov x0, x24
    bl uart_puthex
    adr x0, msg_st_actual
    bl uart_puts
    mov x0, x23
    bl uart_puthex
    adr x0, msg_nl
    bl uart_puts

    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_st_udelay:  .asciz "TIMER-SELFTEST: udelay delta_ns=0x"
msg_st_freq:    .asciz " freq=0x"
msg_st_ticks:   .asciz "TIMER-SELFTEST: ticks expected=0x"
msg_st_actual:  .asciz " actual=0x"
msg_nl:         .asciz "\r\n"
