// drivers/uart/mtk_uart.S — Portable 16550/MTK AP_UART driver implementing uart_ops.
// Parameterized base via mtk_uart_bind(x0 = base_va, w1 = sysclk_hz).
// ZERO PLATFORM_* or UART_* #ifdefs!

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.equ MTK_UART_RBR,     0x00
.equ MTK_UART_THR,     0x00
.equ MTK_UART_IER,     0x04
.equ MTK_UART_FCR,     0x08
.equ MTK_UART_LCR,     0x0C
.equ MTK_UART_MCR,     0x10
.equ MTK_UART_LSR,     0x14
.equ MTK_UART_DLL,     0x00
.equ MTK_UART_DLM,     0x04
.equ MTK_UART_LSR_DR,  (1 << 0)
.equ MTK_UART_LSR_THRE,(1 << 5)

.section .bss
BSS_U64 g_mtk_uart_base
BSS_U32 g_mtk_uart_sysclk

.section .data
.balign 8
.global g_mtk_uart_ops
.type g_mtk_uart_ops, @object
g_mtk_uart_ops:
    .quad mtk_uart_init
    .quad mtk_uart_putc
    .quad mtk_uart_getc_nb
    .quad mtk_uart_rx_irq_enable
.size g_mtk_uart_ops, UART_OPS_SIZE

.section .text

// mtk_uart_bind(x0 = base_va, w1 = sysclk_hz)
FUNC_BEGIN mtk_uart_bind
    ADR_ABS x9, g_mtk_uart_base
    str x0, [x9]
    ADR_ABS x9, g_mtk_uart_sysclk
    str w1, [x9]
    ret
FUNC_END mtk_uart_bind

FUNC_BEGIN mtk_uart_init
    ADR_ABS x9, g_mtk_uart_base
    ldr x1, [x9]
    cbz x1, 1f
    // Disable interrupts, set 8N1, enable FIFOs
    str wzr, [x1, #MTK_UART_IER]
    mov w2, #0x03                    // 8N1
    str w2,  [x1, #MTK_UART_LCR]
    mov w2, #0x07                    // FIFO enable + reset RX/TX
    str w2,  [x1, #MTK_UART_FCR]
    mov w2, #0x08                    // MCR OUT2
    str w2,  [x1, #MTK_UART_MCR]
    mov w0, #E_OK
    ret
1:
    mov w0, #ENODEV
    ret
FUNC_END mtk_uart_init

FUNC_BEGIN mtk_uart_putc
    ADR_ABS x9, g_mtk_uart_base
    ldr x1, [x9]
    cbz x1, 2f
1:
    ldr w2, [x1, #MTK_UART_LSR]
    tst w2, #MTK_UART_LSR_THRE
    b.eq 1b
    str w0, [x1, #MTK_UART_THR]
    mov w0, #E_OK
    ret
2:
    mov w0, #ENODEV
    ret
FUNC_END mtk_uart_putc

FUNC_BEGIN mtk_uart_getc_nb
    ADR_ABS x9, g_mtk_uart_base
    ldr x1, [x9]
    cbz x1, 2f
    ldr w2, [x1, #MTK_UART_LSR]
    tst w2, #MTK_UART_LSR_DR
    b.eq 1f
    ldr w0, [x1, #MTK_UART_RBR]
    and w0, w0, #0xFF
    ret
1:
    mov w0, #EAGAIN
    ret
2:
    mov w0, #ENODEV
    ret
FUNC_END mtk_uart_getc_nb

FUNC_BEGIN mtk_uart_rx_irq_enable
    ADR_ABS x9, g_mtk_uart_base
    ldr x1, [x9]
    cbz x1, 1f
    mov w2, #0x01                    // ERBFI
    str w2, [x1, #MTK_UART_IER]
    mov w0, #E_OK
    ret
1:
    mov w0, #ENODEV
    ret
FUNC_END mtk_uart_rx_irq_enable
