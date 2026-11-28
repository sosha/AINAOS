// kernel/irq/irq.S — AArch64 IRQ dispatcher (EL1, GIC-400).
//
// Entry is vector slot 5 (offset 0x280, IRQ from current EL SPx). The GIC
// delivers the interrupt by writing the interrupt ID to the running priority
// (RPR) at GICC+0x018; the handler reads IAR (GICC+0x00C) to acknowledge.
//
// Flow:
//   irq_handler → gic_ack (read IAR) → dispatch/count → gic_eoi → restore → eret

.section .bss
.align 8
.global g_irq_counter
g_irq_counter:
    .zero 8

.section .text
.global irq_handler
.type irq_handler, @function
irq_handler:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Acknowledge: call gic_ack() → x0 = interrupt ID
    bl gic_ack

    // Increment counter
    adrp x9, g_irq_counter
    add x9, x9, :lo12:g_irq_counter
    ldr x1, [x9]
    add x1, x1, #1
    str x1, [x9]

    // End of interrupt: call gic_eoi(x0 = irq id)
    bl gic_eoi

    // Print the IRQ count via UART (bring-up debug channel).
    // We re-read the counter from memory to avoid clobbering x0-x8 before
    // any future dispatch logic.
    adrp x0, g_irq_counter
    add x0, x0, :lo12:g_irq_counter
    ldr x0, [x0]
    bl uart_puthex

    ldp x29, x30, [sp], #16
    eret
