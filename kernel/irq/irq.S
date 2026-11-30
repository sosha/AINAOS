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

    // Save the interrupted context (caller-saved x0-x18). Every helper we
    // call below (gic_ack, gic_eoi, task_yield, uart_puthex) clobbers these,
    // so without saving them the interrupted task would resume with garbage
    // registers (issue #77).
    stp x0, x1, [sp, #-16]!
    stp x2, x3, [sp, #-16]!
    stp x4, x5, [sp, #-16]!
    stp x6, x7, [sp, #-16]!
    stp x8, x9, [sp, #-16]!
    stp x10, x11, [sp, #-16]!
    stp x12, x13, [sp, #-16]!
    stp x14, x15, [sp, #-16]!
    stp x16, x17, [sp, #-16]!
    str x18, [sp, #-16]!

    // Acknowledge: call gic_ack() → x0 = interrupt ID
    bl gic_ack
    mov x10, x0                       // save IRQ ID

    // Increment counter
    adrp x9, g_irq_counter
    add x9, x9, :lo12:g_irq_counter
    ldr x1, [x9]
    add x1, x1, #1
    str x1, [x9]

    // Timer PPI (IRQ 30) → scheduler tick / yield.
    cmp x10, #30
    b.eq irq_timer_tick

    // Other IRQs: end of interrupt and return.
    mov x0, x10
    bl gic_eoi
    b irq_done

irq_timer_tick:
    // Record tick in the scheduler and yield to the next task.
    // For now the scheduler is a single-task stub (task_yield is a no-op);
    // this is the integration point once context switching lands.
    bl task_yield

    // Re-arm the timer for the next periodic tick. The generic timer is
    // level-sensitive: once it fires the condition stays asserted until a
    // future compare value is programmed. Without reloading CNTP_TVAL_EL0
    // the GIC re-asserts immediately after EOI, producing an interrupt
    // storm (issue #78). timer_rearm computes freq/TIMER_HZ and reloads.
    bl timer_rearm

    mov x0, x10
    bl gic_eoi

irq_done:
    // Print the IRQ count via UART (bring-up debug channel).
    adrp x0, g_irq_counter
    add x0, x0, :lo12:g_irq_counter
    ldr x0, [x0]
    bl uart_puthex

    // Restore the interrupted context (reverse of the entry saves).
    ldr x18, [sp], #16
    ldp x16, x17, [sp], #16
    ldp x14, x15, [sp], #16
    ldp x12, x13, [sp], #16
    ldp x10, x11, [sp], #16
    ldp x8, x9, [sp], #16
    ldp x6, x7, [sp], #16
    ldp x4, x5, [sp], #16
    ldp x2, x3, [sp], #16
    ldp x0, x1, [sp], #16
    ldp x29, x30, [sp], #16
    eret