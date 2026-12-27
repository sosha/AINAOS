// drivers/irq/gicv2.S — Portable GICv2 interrupt controller driver (irq_ops).
// Parameterized GICD/GICC bases from g_board_desc. Zero PLATFORM_* #ifdefs!

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.equ GICD_CTLR,       0x000
.equ GICD_ISENABLER0, 0x100
.equ GICD_ICENABLER0, 0x180
.equ GICC_CTLR,       0x000
.equ GICC_PMR,        0x004
.equ GICC_IAR,        0x00C
.equ GICC_EOIR,       0x010

.section .bss
BSS_U64 g_gicd_base
BSS_U64 g_gicc_base

.section .data
.balign 8
.global g_gicv2_irq_ops
.type g_gicv2_irq_ops, @object
g_gicv2_irq_ops:
    .quad gicv2_init
    .quad gicv2_enable
    .quad gicv2_disable
    .quad gicv2_ack
    .quad gicv2_eoi
.size g_gicv2_irq_ops, IRQ_OPS_SIZE

.section .text

FUNC_BEGIN gicv2_bind_bases
    ADR_ABS x9, g_gicd_base
    str x0, [x9]
    ADR_ABS x9, g_gicc_base
    str x1, [x9]
    ret
FUNC_END gicv2_bind_bases

FUNC_BEGIN gicv2_init
    ADR_ABS x9, g_gicd_base
    ldr x1, [x9]
    ADR_ABS x9, g_gicc_base
    ldr x2, [x9]
    cbz x1, 1f
    cbz x2, 1f
    mov w3, #1
    str w3, [x1, #GICD_CTLR]
    mov w3, #0xFF
    str w3, [x2, #GICC_PMR]
    mov w3, #1
    str w3, [x2, #GICC_CTLR]
    mov w0, #E_OK
    ret
1:
    mov w0, #ENODEV
    ret
FUNC_END gicv2_init

FUNC_BEGIN gicv2_enable
    ADR_ABS x9, g_gicd_base
    ldr x1, [x9]
    cbz x1, 1f
    lsr w2, w0, #5                   // reg_idx = intid / 32
    and w3, w0, #31                  // bit = intid % 32
    mov w4, #1
    lsl w4, w4, w3
    add x1, x1, #GICD_ISENABLER0
    str w4, [x1, x2, lsl #2]
    mov w0, #E_OK
    ret
1:
    mov w0, #ENODEV
    ret
FUNC_END gicv2_enable

FUNC_BEGIN gicv2_disable
    ADR_ABS x9, g_gicd_base
    ldr x1, [x9]
    cbz x1, 1f
    lsr w2, w0, #5
    and w3, w0, #31
    mov w4, #1
    lsl w4, w4, w3
    add x1, x1, #GICD_ICENABLER0
    str w4, [x1, x2, lsl #2]
    mov w0, #E_OK
    ret
1:
    mov w0, #ENODEV
    ret
FUNC_END gicv2_disable

FUNC_BEGIN gicv2_ack
    ADR_ABS x9, g_gicc_base
    ldr x1, [x9]
    cbz x1, 1f
    ldr w0, [x1, #GICC_IAR]
    ret
1:
    mov w0, #1023                    // spurious
    ret
FUNC_END gicv2_ack

FUNC_BEGIN gicv2_eoi
    ADR_ABS x9, g_gicc_base
    ldr x1, [x9]
    cbz x1, 1f
    str w0, [x1, #GICC_EOIR]
1:
    ret
FUNC_END gicv2_eoi
