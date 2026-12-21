// hal/uart_hal.S - AArch64 polled UART driver.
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
//   IER      0x04, LCR 0x0C, FCR 0x08, DLL 0x00, DLM 0x04, MCR 0x10 (OUT2 bit3)

.section .data
.balign 8
uart_base:
    .quad 0
.balign 8
uart_is_pl011:
    .quad 0

// ---- receive ring (issue #22) -------------------------------------------
// Single producer (UART RX IRQ) / single consumer (shell). Indices are
// 32-bit; the buffer is 256 bytes and indices are masked to 0xff. head is
// advanced by the consumer, tail by the producer.
.section .bss
.balign 8
.global g_uart_irq
g_uart_irq:
    .zero 8                          // routed RX IRQ ID (0 = RX disabled)
.balign 4
uart_rx_head:
    .zero 4
uart_rx_tail:
    .zero 4
.balign 4
uart_rx_buf:
    .skip 256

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

// uart_calc_divisor - compute the 16550/MTK UART baud divisor for 921600 bps.
//   - On MT6795 (`UART_MT6795`): UART_SYSCLK = 26 MHz, HIGHSPEED = 3 mode:
//       high_div = ((26000000 / 921600) >> 8) + 1 = 1
//   - Generic (`#else`): read CNTFRQ_EL0 directly (not g_timer_freq, which is
//       still 0 before timer_init() runs) and compute CNTFRQ_EL0 / (16 * 921600).
// Returns x0 = divisor (at least 1).
.global uart_calc_divisor
.type uart_calc_divisor, @function
uart_calc_divisor:
#ifdef UART_MT6795
    movz x4, #0x018C, lsl #16
    movk x4, #0xBA80                 // x4 = 26,000,000 Hz (MT6795 UART_SYSCLK)
    movz x5, #0x000E, lsl #16
    movk x5, #0x1000                 // x5 = 921,600 baud
    udiv x0, x4, x5
    lsr x0, x0, #8
    add x0, x0, #1                   // high_div = ((clock / baud) >> 8) + 1 (= 1)
    ret
#else
    mrs x4, cntfrq_el0               // read timer freq directly before timer_init()
    cbz x4, 1f
    movz x5, #0x00E1, lsl #16        // 16 * 921600 = 14,745,600 = 0xE10000
    udiv x0, x4, x5                  // x0 = CNTFRQ_EL0 / (16 * BAUD)
    cbnz x0, 2f                      // nonzero divisor: done
1:
    mov x0, #1                       // fallback
2:
    ret
#endif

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
    // PL011 path: configure the line and enable RX here, not just in
    // uart_rx_init (issue #100). Bytes typed or piped during boot must land in
    // the RX FIFO instead of being discarded while RXE = 0. LCR_H is set
    // before UARTEN so the FIFO is enabled and bytes are 8-bit.
    add x2, x0, #0x2c
    mov w4, #0x70            // WLEN=8 bits (0x60) | FEN (0x10)
    str w4, [x2]             // UARTLCR_H
    add x2, x0, #0x30
    mov w4, #0x301           // UARTEN=1, TXE=1, RXE=1
    str w4, [x2]             // UARTCR
    b uart_init_done
uart_init_16550:
#ifdef UART_MT6795
    // Ungate UART0 clock: MT_CG_PERI_UART0 = PERI bit 19 (mt_clkmgr.h);
    // PERI_PDN0_CLR @0x10003010, write mask = ungate (same register/bit
    // pattern as the verified USB0 unlock, bit10). An unclocked UART can
    // read back stuck LSR bits (DR stuck -> RX IRQ storm / drain spin).
    movz x11, #0x3010
    movk x11, #0x1000, lsl #16       // 0x10003010 PERI_PDN0_CLR
    movz w4, #0x8000, lsl #16        // 1 << 19
    str w4, [x11]
    dsb sy
    // MT6795 high-speed 921600 baud sequence @ 26 MHz UART_SYSCLK (mtk_uart.c):
    // Select 26 MHz clock (UART_RATE_FIX_AD +0x34 = 0) and HIGHSPEED = 3 (+0x24)
    str wzr, [x0, #0x34]             // UART_RATE_FIX_AD = 0 (26 MHz)
    mov w4, #3
    str w4, [x0, #0x24]              // UART_HIGHSPEED = 3
#endif
    // DLAB=1 (LCR +0x0c = 0x80), DLL (+0x00) = divisor[7:0], DLM (+0x04) = divisor[15:8]
    mov w4, #0x80
    str w4, [x0, #0x0c]              // LCR: DLAB = 1
    and w4, w3, #0xff
    str w4, [x0, #0x00]              // DLL = low byte
    ubfx w4, w3, #8, #8
    str w4, [x0, #0x04]              // DLM = high byte (not low byte!)
    // LCR = 8N1, DLAB=0
    mov w4, #0x03
    str w4, [x0, #0x0c]              // LCR: 8N1
#ifdef UART_MT6795
    // Sample count/point + fractional divider for 26 MHz -> 921600 baud
    mov w4, #27                      // (26000000 / (1 * 921600)) - 1
    str w4, [x0, #0x28]              // UART_SAMPLE_COUNT
    mov w4, #13                      // (27 + 1) / 2 - 1
    str w4, [x0, #0x2c]              // UART_SAMPLE_POINT
    mov w4, #0x05                    // MTK 921600 @ 26 MHz frac tuning
    str w4, [x0, #0x54]              // UART_FRACDIV_L
    str wzr, [x0, #0x58]             // UART_FRACDIV_M
#endif
    // FCR = enable FIFO, clear TX/RX
    mov w4, #0x07
    str w4, [x0, #0x08]              // FCR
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
    // Poll LSR (offset 0x14, bit 5 = THRE) with a bounded timeout so an
    // unclocked / disabled UART (e.g. user build printk.disable_uart=1) never
    // deadlocks early boot before MMU/display init runs.
    mov w5, #0x400
1:
    ldrb w0, [x2, #0x14]             // read LSR
    tst w0, #0x20                    // test bit 5 = THRE
    b.ne 2f                          // THRE set: write char
    subs w5, w5, #1
    b.ne 1b
2:
    strb w1, [x2]                    // TX holding reg write
uart_putc_done:
    // Tee to the CDC-ACM TX ring when enabled (#58): push is a leaf
    // preserving w1/x0-x8 (x9-x14 only), so save x30 around the call.
    stp x29, x30, [sp, #-16]!
    bl usb_cdc_tx_push
    ldp x29, x30, [sp], #16
    mov w0, w1
    b fb_console_putc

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

// ---- UART receive (issue #22) -------------------------------------------
// uart_rx_init(x0=irq) — enable the UART receiver and route its IRQ.
//   QEMU PL011: RXIM (UARTIMSC bit 4); IRQ 33 (SPI 1).
//   16550/MT6795: MCR.OUT2 + IER bit 0; MT6795 boot passes UART0 INTID 123
//   (stock DTB AP_UART0 SPI 91 + 32; see boot/start.S).
// x0 = 0 disables RX IRQ (SHELL_POLLED test image; polled fallback remains).
.global uart_rx_init
.type uart_rx_init, @function
uart_rx_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0

    adrp x9, g_uart_irq
    add x9, x9, :lo12:g_uart_irq
    str x19, [x9]
    cbz x19, rx_init_done            // 0 = RX disabled

    adrp x9, uart_base
    add x9, x9, :lo12:uart_base
    ldr x9, [x9]
    cbz x9, rx_init_done

    adrp x10, uart_is_pl011
    add x10, x10, :lo12:uart_is_pl011
    ldr x10, [x10]
    cbz x10, rx_init_16550

    // PL011: uart_init already set LCR_H = 8N1 + FIFO and UARTCR =
    // UARTEN|TXE|RXE. Do NOT write UARTCR = 0 here: disabling the UART flushes
    // the receive FIFO, which drops any type-ahead buffered during boot
    // (issue #100). OR the enable bits in place so a live FIFO survives, then
    // unmask the receive interrupt and clear any stale one.
    ldr w11, [x9, #0x30]             // UARTCR (read current)
    mov w12, #0x301                  // UARTEN | TXE | RXE
    orr w11, w11, w12                // ensure RXE without disabling UART
    str w11, [x9, #0x30]             // UARTCR
    mov w11, #0x10
    str w11, [x9, #0x44]             // UARTICR = RXIC (clear stale)
    mov w11, #0x10
    str w11, [x9, #0x38]             // UARTIMSC = RXIM (unmask RX)
    // Drain any bytes that arrived before the RX interrupt was live (boot-time
    // type-ahead, issue #100). Relying on the interrupt to re-assert for data
    // already in the FIFO is not portable: QEMU latches the RX interrupt level
    // and a cleared/late-armed mask leaves buffered bytes stranded. Moving them
    // into the software ring here means the shell sees them as normal input.
    bl uart_rx_irq
    b rx_init_route

rx_init_16550:
    // 16550 (MT6795 word-scaled layout): assert MCR.OUT2 (reg 4 -> offset
    // 0x10, bit 3) so received-data interrupts reach the GIC, then enable
    // "received data available" in IER (reg 1 -> offset 0x04, bit 0).
    ldrb w11, [x9, #0x10]
    orr w11, w11, #0x08
    strb w11, [x9, #0x10]
    ldrb w11, [x9, #0x04]
    orr w11, w11, #1
    strb w11, [x9, #0x04]
    // Drain any bytes that arrived before the IRQ was routed (same
    // type-ahead concern as the PL011 path, #100/#111): reading RBR via
    // uart_rx_irq clears the data-ready condition into the software ring.
    bl uart_rx_irq

rx_init_route:
    mov x0, x19
    mov x1, #0x40
    bl gic_route

rx_init_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// uart_rx_push(w0 = byte) — append to the ring, dropping if full.
// Leaf function: only clobbers x9-x15 so callers may keep values in x19+.
// Global since #58: hal/usb_cdc.S pushes EP2 bulk bytes here.
.global uart_rx_push
.type uart_rx_push, @function
uart_rx_push:
    adrp x9, uart_rx_tail
    add x9, x9, :lo12:uart_rx_tail
    ldr w10, [x9]                    // tail
    adrp x11, uart_rx_head
    add x11, x11, :lo12:uart_rx_head
    ldr w12, [x11]                   // head
    add w13, w10, #1
    and w13, w13, #0xff              // next tail
    cmp w13, w12
    b.eq 1f                          // full: drop the byte
    adrp x14, uart_rx_buf
    add x14, x14, :lo12:uart_rx_buf
    and w15, w10, #0xff
    add x14, x14, x15
    strb w0, [x14]
    dmb ish                          // publish data before the tail
    str w13, [x9]
1:
    ret

// uart_rx_irq — drain the RX FIFO into the ring. Called from the IRQ handler.
.global uart_rx_irq
.type uart_rx_irq, @function
uart_rx_irq:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov w22, #64                       // drain bound: a stuck DR/RXFE (unclocked
                                       // UART reads back stuck bits on MT6795)
                                       // must never spin forever (init + IRQ)

    adrp x19, uart_base
    add x19, x19, :lo12:uart_base
    ldr x19, [x19]
    cbz x19, rx_irq_done

    adrp x20, uart_is_pl011
    add x20, x20, :lo12:uart_is_pl011
    ldr x20, [x20]
    cbz x20, rx_irq_16550

    // PL011: read UARTDR until the RX FIFO is empty (FR.RXFE = bit 4).
pl011_rx_loop:
    ldr w21, [x19, #0x18]            // UARTFR
    tst w21, #0x10                   // RXFE
    b.ne pl011_rx_clear
    ldr w21, [x19]                   // UARTDR (read clears the RX IRQ)
    and w0, w21, #0xff
    bl uart_rx_push
    subs w22, w22, #1
    b.ne pl011_rx_loop
    b pl011_rx_clear
pl011_rx_clear:
    mov w21, #0x10
    str w21, [x19, #0x44]            // UARTICR = RXIC
    b rx_irq_done

    // 16550: read RBR while LSR.DR = bit 0.
rx_irq_16550:
rx16550_loop:
    ldrb w21, [x19, #0x14]           // LSR
    tst w21, #1                      // DR
    b.eq rx_irq_done
    ldrb w21, [x19]                  // RBR
    mov w0, w21
    bl uart_rx_push
    subs w22, w22, #1
    b.ne rx16550_loop
    b rx_irq_done                    // FIFO deeper than bound: level IRQ re-fires

rx_irq_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// uart_getc_nb -> w0 = next byte (0-255), or -1 if the ring is empty.
.global uart_getc_nb
.type uart_getc_nb, @function
uart_getc_nb:
    adrp x9, uart_rx_head
    add x9, x9, :lo12:uart_rx_head
    ldr w10, [x9]                    // head
    adrp x11, uart_rx_tail
    add x11, x11, :lo12:uart_rx_tail
    ldr w12, [x11]                   // tail
    cmp w10, w12
    b.eq 2f                          // empty: maybe poll the hardware
    dmb ish                          // observe data before the tail
    adrp x13, uart_rx_buf
    add x13, x13, :lo12:uart_rx_buf
    and w14, w10, #0xff
    add x13, x13, x14
    ldrb w0, [x13]
    add w10, w10, #1
    and w10, w10, #0xff
    str w10, [x9]
    ret
2:
    // Polled fallback when the RX interrupt is not routed (e.g. MT6795 until
    // its UART IRQ is verified). With RX IRQs on, an empty ring means the
    // handler has nothing more to drain, so report empty.
    adrp x9, g_uart_irq
    add x9, x9, :lo12:g_uart_irq
    ldr x9, [x9]
    cbnz x9, 4f                      // RX IRQ enabled: ring is authoritative
    adrp x9, uart_base
    add x9, x9, :lo12:uart_base
    ldr x9, [x9]
    cbz x9, 4f
    adrp x10, uart_is_pl011
    add x10, x10, :lo12:uart_is_pl011
    ldr x10, [x10]
    cbz x10, 3f
    // PL011: UARTFR.RXFE (bit 4) clear means a byte is waiting.
    ldr w11, [x9, #0x18]
    tst w11, #0x10
    b.ne 4f
    ldr w0, [x9]
    and w0, w0, #0xff
    ret
3:
    // 16550: LSR.DR (bit 0) set means a byte is waiting.
    ldrb w11, [x9, #0x14]
    tst w11, #1
    b.eq 4f
    ldrb w0, [x9]
    ret
4:
    mov w0, #-1
    ret

// uart_putdec — print x0 as an unsigned decimal integer.
.global uart_putdec
.type uart_putdec, @function
uart_putdec:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x22, #10
    cbnz x19, 1f
    mov w1, #48                      // "0"
    bl uart_putc
    b 9f
1:
    mov x20, #1                      // divisor = largest power of 10 <= value
2:
    udiv x21, x19, x22
    cmp x20, x21
    b.hi 3f
    mul x20, x20, x22
    b 2b
3:
    udiv x21, x19, x20               // digit
    msub x19, x21, x20, x19          // value -= digit * divisor
    add w1, w21, #48
    bl uart_putc
    udiv x20, x20, x22               // divisor /= 10
    cbnz x20, 3b
9:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.size uart_init, . - uart_init
.size uart_putc, . - uart_putc
.size uart_puts, . - uart_puts
.size uart_puthex, . - uart_puthex
.size uart_puthex_min, . - uart_puthex_min
.size uart_rx_init, . - uart_rx_init
.size uart_rx_irq, . - uart_rx_irq
.size uart_getc_nb, . - uart_getc_nb
.size uart_putdec, . - uart_putdec
.size uart_set_base, . - uart_set_base
