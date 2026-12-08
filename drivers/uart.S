// drivers/uart.S - AArch64 polled UART driver.
// Supports two layouts, selected at uart_set_base() time:
//   - QEMU virt PL011:     base 0x09000000,  is_pl011 = 1
//   - MT6795 real hardware: UART3 0x11005000 / UART0 0x11002000, is_pl011 = 0
//
// PL011 registers:
//   UARTDR   0x00  data register (write-only for TX)
//   UARTFR   0x18  flag register: bit7 TXFF (TX FIFO full), bit5 TXFE (empty)
//   UARTCR   0x30  control: bit0 UARTEN, bit8 TXE
//
// 16550 registers (MT6795 8250-compatible, 4-byte-aligned layout):
//   THR      0x00  transmitter holding register
//   LSR      0x14  line status: bit5 THRE
//   IER      0x04, LCR 0x0C, FCR 0x08, DLL 0x00, DLM 0x04

.section .data
.balign 8
uart_base:
    .quad 0
.balign 8
uart_is_pl011:
    .quad 0

.section .text
.align 4

// uart_set_base - x0 = base address of the UART to use.
// Detects QEMU PL011 at 0x09000000 → is_pl011 = 1.
.global uart_set_base
.type uart_set_base, @function
uart_set_base:
    adrp x1, uart_base
    add x1, x1, :lo12:uart_base
    str x0, [x1]
    movz x1, #0x0900, lsl #16   // x1 = 0x09000000 (QEMU PL011)
    mov x2, x0
    cmp x2, x1
    b.ne 1f
    // QEMU PL011 detected → is_pl011 = 1.
    adrp x2, uart_is_pl011
    add x2, x2, :lo12:uart_is_pl011
    mov w3, #1
    str w3, [x2]
    ret
1:
    adrp x2, uart_is_pl011
    add x2, x2, :lo12:uart_is_pl011
    mov w3, #0
    str w3, [x2]
    ret

// uart_calc_divisor - approximate the 16550/PL011 baud divisor.
//   divisor = CNTFRQ_EL0 / (16 * BAUD)   with BAUD = 921600 (MT6795 console)
//
// NOTE: a real 16550 divisor is derived from the UART reference clock, not the
// system counter (CNTFRQ_EL0). CNTFRQ is used here as a stand-in; the result
// must be validated against the actual MT6795 UART clock on hardware. The QEMU
// PL011 path ignores the divisor entirely.
//
// Returns x0 = divisor, or 1 if CNTFRQ is unavailable / too small.
.global uart_calc_divisor
.type uart_calc_divisor, @function
uart_calc_divisor:
    adrp x4, g_timer_freq
    add x4, x4, :lo12:g_timer_freq
    ldr x4, [x4]                     // x4 = CNTFRQ_EL0 (Hz)
    cbz x4, 1f
    movz x5, #0x00E1, lsl #16        // 16 * 921600 = 14,745,600 = 0xE10000
    udiv x0, x4, x5                  // x0 = CNTFRQ / (16 * BAUD)
    cbnz x0, 2f                      // nonzero divisor: done
1:
    mov x0, #1                       // fallback
2:
    ret

// uart_init - x0 = base, x1 = baud divisor (computed by uart_calc_divisor).
.global uart_init
.type uart_init, @function
uart_init:
    stp x2, x3, [sp, #-16]!
    mov x2, x0          // base address
    mov x3, x1          // baud divisor (computed below)
    adrp x4, uart_is_pl011
    add x4, x4, :lo12:uart_is_pl011
    ldr x4, [x4]
    cbz x4, uart_init_16550
    // PL011 path: set UARTCR (0x30) = UARTEN | TXE
    add x2, x0, #0x30
    mov w4, #0x101           // UARTEN=1, TXE=1
    str w4, [x2]
    b uart_init_done
uart_init_16550:
    // DLAB=1, DLL = divisor low (offset 0x0c LCR)
    add x2, x2, #0x0c
    mov w4, #0x80
    str w4, [x2]
    add x2, x0, #0x00
    strb w3, [x2]
    // DLM = divisor high (offset 0x04)
    add x2, x0, #0x04
    strb w3, [x2]
    // LCR = 8N1, DLAB=0
    add x2, x0, #0x0c
    mov w4, #0x03
    str w4, [x2]
    // FCR = enable FIFO, clear TX/RX, 14-byte trigger
    add x2, x0, #0x08
    mov w4, #0x07
    strb w4, [x2]
uart_init_done:
    ldp x2, x3, [sp], #16
    ret

// uart_putc - w1 = character to send.
// Writes to the data register at uart_base+0x00 (PL011 UARTDR and 16550 THR
// are both at offset 0x00). uart_base / uart_is_pl011 are set by uart_set_base
// so one call site works for QEMU PL011 at 0x09000000 and MT6795 UART0 at
// 0x11002000.
//
// Transmit flow control (issue #79): on real hardware the UART has a finite
// transmit FIFO; writing faster than the line drains silently drops bytes.
// For the MT6795 16550 path we poll LSR bit 5 (THRE) before writing so the
// FIFO never overflows. The QEMU PL011 path writes directly (its FIFO is
// effectively unbounded in nographic mode).
.global uart_putc
.type uart_putc, @function
uart_putc:
    adrp x2, uart_base
    add x2, x2, :lo12:uart_base
    ldr x2, [x2]                     // x2 = uart_base
    cbz x2, uart_putc_done           // base not set yet: drop the char
    // NOTE: the character arrives in w1. Use x4 for the flag so the character
    // is not clobbered (regression #90: loading into x1 overwrote the char).
    adrp x4, uart_is_pl011
    add x4, x4, :lo12:uart_is_pl011
    ldr x4, [x4]                     // x4 = is_pl011 flag
    cbz x4, path_16550               // 16550/MT6795 needs flow control
    // QEMU PL011: write directly.
    strb w1, [x2]
    b uart_putc_done
path_16550:
    // Poll LSR (offset 0x14, bit 5 = THRE) until TX holding reg is empty.
1:
    ldrb w0, [x2, #0x14]             // read LSR
    tst w0, #0x20                     // test bit 5 = THRE
    b.eq 1b                           // spin until THRE set
    strb w1, [x2]                     // TX holding reg empty: write char
uart_putc_done:
    ret

// uart_puts - ...

// uart_puts - x0 = NUL-terminated string
.global uart_puts
.type uart_puts, @function
uart_puts:
    stp x19, x30, [sp, #-16]!
    mov x19, x0           // x19 = string pointer (callee-saved)
1:
    ldrb w3, [x19], #1
    cbz w3, 2f
    mov w1, w3
    bl uart_putc
    b 1b
2:
    ldp x19, x30, [sp], #16
    ret

// uart_puthex - x0 = value, prints 16 hex digits (full 64-bit), MSB first.
// NOTE: uart_putc clobbers x2/x4 (and x0 on the 16550 path), so keep the
// value/count in callee-saved regs.
.global uart_puthex
.type uart_puthex, @function
uart_puthex:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // value
    mov x20, #60                     // shift: 60, 56, ..., 0 (MSB first)
hex_loop:
    lsr x4, x19, x20
    and w4, w4, #0xf
    add w4, w4, #0x30
    cmp w4, #0x3a
    blt hex_store
    add w4, w4, #0x7
hex_store:
    mov w1, w4
    bl uart_putc
    subs x20, x20, #4
    b.ge hex_loop
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.global uart_puthex_min
.type uart_puthex_min, @function
// uart_puthex_min - x0 = value, prints hex with no leading zeros (at least "0").
// Used for frame numbers and symbol offsets where 16 digits would be noise.
uart_puthex_min:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, #60
min_skip:
    lsr x4, x19, x20
    and w4, w4, #0xf
    cbnz w4, min_emit
    subs x20, x20, #4
    b.ge min_skip
    mov w1, #48                    // all zero: print "0"
    bl uart_putc
    b min_done
min_emit:
    lsr x4, x19, x20
    and w4, w4, #0xf
    add w4, w4, #48
    cmp w4, #58
    blt min_store
    add w4, w4, #7
min_store:
    mov w1, w4
    bl uart_putc
    subs x20, x20, #4
    b.ge min_emit
min_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.size uart_init, . - uart_init
.size uart_putc, . - uart_putc
.size uart_puts, . - uart_puts
.size uart_puthex, . - uart_puthex
.size uart_puthex_min, . - uart_puthex_min
.size uart_set_base, . - uart_set_base
