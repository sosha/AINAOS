// boot/panic.S — coded PANIC handler used by all exception vectors (#18).
//
// panic(w0 = code) identifies the panic class so the failure is still
// diagnosable when UART and display are unavailable: after the UART banner
// and the expdb record it blinks the LED `code` times (short/long pattern),
// repeating forever. The loop runs with interrupts masked (vector/fault
// entry already masks them; nothing here enables them).
//
// Code table (full rationale in docs/hardware/panic.md):
//   P01 (1) data abort            P05 (5) other synchronous fault
//   P02 (2) instruction abort     P06 (6) FIQ entry
//   P03 (3) undefined instruction P07 (7) SError / A32 entry
//   P04 (4) boot failure          P08 (8) nested fault in reporter
// Any out-of-range code clamps to P05. The LED itself is still the
// software flag in hal/led_hal.S: the GPIO write lands once the MT6795
// LED pin/mux is confirmed on hardware (see led_toggle).

.section .bss
.align 8
.global g_panic_code
g_panic_code:
    .zero 8                          // last validated panic code (1..8)

.section .text
.align 4

// panic(w0 = code) — validate, report, blink. Never returns.
.global panic
.type panic, @function
panic:
    // Validate + publish the code (global, so callee register use in the
    // UART/expdb calls below cannot corrupt it).
    mov w1, w0
    cmp w1, #1
    b.lo 1f
    cmp w1, #8
    b.hi 1f
    b 2f
1:
    mov w1, #5                       // clamp: unspecified/other
2:
    adrp x9, g_panic_code
    add x9, x9, :lo12:g_panic_code
    str x1, [x9]

    adr x0, msg_panic
    bl uart_puts

    adr x0, msg_code_prefix
    bl uart_puts
    adrp x9, g_panic_code
    add x9, x9, :lo12:g_panic_code
    ldr x1, [x9]
    add w1, w1, #'0'
    bl uart_putc                   // NOTE: uart_putc takes the char in w1
    adr x0, msg_space
    bl uart_puts
    adrp x9, g_panic_code
    add x9, x9, :lo12:g_panic_code
    ldr x0, [x9]
    bl panic_code_name
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts

    // Best-effort persistent record (#108). expdb_log_str returns -ENODEV
    // without touching storage unless expdb_init already succeeded, and
    // its reentrancy guard returns -EBUSY if the fault happened inside
    // the MMC write itself. The result is deliberately ignored: UART +
    // LED blink below remain the fallback.
    mov x0, #0                       // EXPDB_LVL_PANIC
    adr x1, msg_panic_comp
    adr x2, msg_panic_rec
    bl expdb_log_str

    bl led_init
    adrp x9, g_panic_code
    add x9, x9, :lo12:g_panic_code
    ldr x0, [x9]
    b panic_blink

// Vector trampolines: FIQ and SError entries carry no ESR classification,
// so they stamp their code and join the common panic path.
.global panic_fiq
.type panic_fiq, @function
panic_fiq:
    mov w0, #6                       // P06 async FIQ entry
    b panic

.global panic_serror
.type panic_serror, @function
panic_serror:
    mov w0, #7                       // P07 SError / A32 entry
    b panic

// panic_code_name(w0 = code) -> x0 = name string (default: code 5 name).
.global panic_code_name
.type panic_code_name, @function
panic_code_name:
    cmp w0, #1
    b.eq 101f
    cmp w0, #2
    b.eq 102f
    cmp w0, #3
    b.eq 103f
    cmp w0, #4
    b.eq 104f
    cmp w0, #6
    b.eq 106f
    cmp w0, #7
    b.eq 107f
    cmp w0, #8
    b.eq 108f
    adr x0, msg_name_other
    ret
101:
    adr x0, msg_name_dabort
    ret
102:
    adr x0, msg_name_iabort
    ret
103:
    adr x0, msg_name_undef
    ret
104:
    adr x0, msg_name_boot
    ret
106:
    adr x0, msg_name_fiq
    ret
107:
    adr x0, msg_name_serror
    ret
108:
    adr x0, msg_name_nested
    ret

// panic_blink(w0 = count) — blink `count` times, pause, repeat. Never
// returns. Publishes the count to g_panic_code first so direct callers
// (nested-fault path in kernel/irq/fault.S) share the same state.
.global panic_blink
.type panic_blink, @function
panic_blink:
    adrp x9, g_panic_code
    add x9, x9, :lo12:g_panic_code
    str x0, [x9]
1:                                     // group start
    mov w20, #0                      // blink index
2:
    bl led_toggle                    // LED on
    bl panic_delay_short
    bl led_toggle                    // LED off
    bl panic_delay_short
    add w20, w20, #1
    adrp x9, g_panic_code
    add x9, x9, :lo12:g_panic_code
    ldr x10, [x9]
    cmp x20, x10
    b.lo 2b
    bl panic_delay_long              // inter-group pause
    b 1b

// Busy-wait delays from CNTFRQ_EL0 (no interrupts, no timer dependency
// beyond the architectural counter read). Fallback constant if CNTFRQ
// reads as zero (very early boot). Clobbers x1 only.
panic_delay_short:
    mrs x1, cntfrq_el0
    cbz x1, panic_delay_fallback
    lsr x1, x1, #3                   // ~1/8 s of counter time
    b panic_delay_spin
panic_delay_long:
    mrs x1, cntfrq_el0
    cbz x1, panic_delay_fallback
    b panic_delay_spin               // ~1 s of counter time
panic_delay_fallback:
    movz x1, #0x4000, lsl #16        // 16M spin iterations
panic_delay_spin:
    subs x1, x1, #1
    b.ne panic_delay_spin
    ret

.section .rodata
msg_panic:
    .asciz "AINAOS PANIC\r\n"
msg_code_prefix:
    .asciz "  code P0"
msg_space:
    .asciz " "
msg_crlf:
    .asciz "\r\n"
msg_name_dabort:
    .asciz "data abort"
msg_name_iabort:
    .asciz "instruction abort"
msg_name_undef:
    .asciz "undefined instruction"
msg_name_boot:
    .asciz "boot failure"
msg_name_other:
    .asciz "other synchronous fault"
msg_name_fiq:
    .asciz "FIQ"
msg_name_serror:
    .asciz "SError/A32 entry"
msg_name_nested:
    .asciz "nested fault in reporter"
msg_panic_comp:
    .asciz "panic"
msg_panic_rec:
    .asciz "AINAOS PANIC"
