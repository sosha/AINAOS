// drivers/uart/pl011.S — Portable PL011 UART driver implementing uart_ops.
// Parameterized base via pl011_bind_base(x0 = base_va). Zero PLATFORM_* #ifdefs!

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.equ PL011_DR,     0x00
.equ PL011_FR,     0x18
.equ PL011_IBRD,   0x24
.equ PL011_FBRD,   0x28
.equ PL011_LCRH,   0x2C
.equ PL011_CR,     0x30
.equ PL011_IMSC,   0x38
.equ PL011_FR_TXFF,(1 << 5)
.equ PL011_FR_RXFE,(1 << 4)

.section .bss
BSS_U64 g_pl011_base

.section .data
.balign 8
.global g_pl011_uart_ops
.type g_pl011_uart_ops, @object
g_pl011_uart_ops:
    .quad pl011_init
    .quad pl011_putc
    .quad pl011_getc_nb
    .quad pl011_rx_irq_enable
.size g_pl011_uart_ops, UART_OPS_SIZE

.section .text

FUNC_BEGIN pl011_bind_base
    ADR_ABS x9, g_pl011_base
    str x0, [x9]
    ret
FUNC_END pl011_bind_base

FUNC_BEGIN pl011_init
    ADR_ABS x9, g_pl011_base
    ldr x1, [x9]
    cbz x1, 1f
    str wzr, [x1, #PL011_CR]
    mov w2, #0x70                    // 8N1 + FIFO enable
    str w2,  [x1, #PL011_LCRH]
    mov w2, #0x301                   // UARTEN | TXE | RXE
    str w2,  [x1, #PL011_CR]
    mov w0, #E_OK
    ret
1:
    mov w0, #ENODEV
    ret
FUNC_END pl011_init

FUNC_BEGIN pl011_putc
    ADR_ABS x9, g_pl011_base
    ldr x1, [x9]
    cbz x1, 2f
1:
    ldr w2, [x1, #PL011_FR]
    tst w2, #PL011_FR_TXFF
    b.ne 1b
    str w0, [x1, #PL011_DR]
    mov w0, #E_OK
    ret
2:
    mov w0, #ENODEV
    ret
FUNC_END pl011_putc

FUNC_BEGIN pl011_getc_nb
    ADR_ABS x9, g_pl011_base
    ldr x1, [x9]
    cbz x1, 2f
    ldr w2, [x1, #PL011_FR]
    tst w2, #PL011_FR_RXFE
    b.ne 1f
    ldr w0, [x1, #PL011_DR]
    and w0, w0, #0xFF
    ret
1:
    mov w0, #EAGAIN
    ret
2:
    mov w0, #ENODEV
    ret
FUNC_END pl011_getc_nb

FUNC_BEGIN pl011_rx_irq_enable
    ADR_ABS x9, g_pl011_base
    ldr x1, [x9]
    cbz x1, 1f
    mov w2, #(1 << 4)                // RXIM
    str w2, [x1, #PL011_IMSC]
    mov w0, #E_OK
    ret
1:
    mov w0, #ENODEV
    ret
FUNC_END pl011_rx_irq_enable
