// drivers/uart.S — AArch64 polled UART driver (MT6795 UART3/UART0 and QEMU PL011)
//
// Text channel for early boot. Depends on a global "uart_base" that is set
// via uart_set_base before use.
//
// Supported register layout: 16550-compatible LSR/FCR/LCR with THRE at bit 5.
//   - QEMU virt PL011:      UART0 base 0x09000000
//   - MT6795 real hardware: UART3 base 0x11005000, UART0 base 0x11002000

.section .data
.balign 8
uart_base:
    .quad 0

.section .text
.align 4

// uart_set_base — x0 = base address of the UART to use
.global uart_set_base
.type uart_set_base, @function
uart_set_base:
    adrp x1, uart_base
    add x1, x1, :lo12:uart_base
    str x0, [x1]
    ret

// uart_init — x0 = base, x1 = baud divisor (DLL value)
.global uart_init
.type uart_init, @function
uart_init:
    stp x2, x3, [sp, #-16]!
    mov x2, x0
    mov x3, x1
    // DLAB=1, DLL = divisor low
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
    ldp x2, x3, [sp], #16
    ret

// uart_putc — w1 = character to send
.global uart_putc
.type uart_putc, @function
uart_putc:
    adrp x2, uart_base
    add x2, x2, :lo12:uart_base
    ldr x2, [x2]
    add x2, x2, #0x14
    ldrb w3, [x2]
    tst w3, #0x20
    b.ne 1f
    b uart_putc
1:
    add x2, x2, #-0x14
    strb w1, [x2]
    ret

// uart_puts — x0 = NUL-terminated string
.global uart_puts
.type uart_puts, @function
uart_puts:
    mov x2, x0
1:
    ldrb w3, [x2], #1
    cbz w3, 2f
    mov w1, w3
    bl uart_putc
    b 1b
2:
    ret

// uart_puthex — x0 = value, prints 8 hex digits, no leading separator logic
.global uart_puthex
.type uart_puthex, @function
uart_puthex:
    stp x2, x3, [sp, #-16]!
    mov x2, x0
    mov x3, #8
hex_loop:
    and w4, w2, #0xf
    add w4, w4, #0x30
    cmp w4, #0x3a
    blt hex_store
    add w4, w4, #0x7
hex_store:
    mov w1, w4
    bl uart_putc
    lsr w2, w2, #4
    subs x3, x3, #1
    cbz x3, hex_done
    b hex_loop
hex_done:
    ldp x2, x3, [sp], #16
    ret

.size uart_init, . - uart_init
.size uart_putc, . - uart_putc
.size uart_puts, . - uart_puts
.size uart_puthex, . - uart_puthex
.size uart_set_base, . - uart_set_base
