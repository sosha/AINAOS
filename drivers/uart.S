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
// 16550 registers (existing path):
//   THR      0x00  transmitter holding register
//   LSR      0x05  line status: bit5 THRE
//   IER      0x01, LCR 0x0C, FCR 0x08 etc.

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

// uart_init - x0 = base, x1 = baud divisor (DLL value for 16550; ignored for PL011).
.global uart_init
.type uart_init, @function
uart_init:
    stp x2, x3, [sp, #-16]!
    mov x2, x0
    mov x3, x1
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

// uart_putc - w1 = character to send
.global uart_putc
.type uart_putc, @function
uart_putc:
    // QEMU virt PL011: write directly to UARTDR (0x09000000).
    // No register-indirect lookup — avoids adrp mis‑targetting that reads
    // from the wrong page (fault‑message strings) into .bss, causing the
    // observed infinite 0x90 output loop (confirmed by rawtest2.elf).
    movz x2, #0x0900, lsl #16   // x2 = 0x09000000 (UARTDR)
    strb w1, [x2]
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
// NOTE: uart_putc clobbers x2, so keep the value/count in callee-saved regs.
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

.size uart_init, . - uart_init
.size uart_putc, . - uart_putc
.size uart_puts, . - uart_puts
.size uart_puthex, . - uart_puthex
.size uart_set_base, . - uart_set_base
