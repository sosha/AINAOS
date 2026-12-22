// kernel/irq/irq.S — AArch64 IRQ dispatcher (EL1, GIC-400).
//
// Entry is vector slot 5 (offset 0x280, IRQ from current EL SPx). The hardware
// has already saved the interrupted PC/PSTATE in ELR_EL1/SPSR_EL1 and masked
// IRQs (PSTATE.I = 1), so the handler runs with IRQs disabled and cannot nest.
//
// Policy (issue #96): IRQs do NOT preempt the cooperative scheduler. The
// handler runs to completion on a dedicated IRQ stack, saves and restores the
// FULL interrupted context, acknowledges, re-arms the timer, EOIs and eret's
// back to the exact interrupted instruction. task_yield is never called from
// the ISR, so the coroutine (ret-based) switch and the exception (eret-based)
// return are never mixed. Preemption stays cooperative: tasks yield themselves.
//
// Flow:
//   save x29/x30/x9 on the interrupted stack, switch to irq_stack
//   save x0-x28 on irq_stack
//   gic_ack -> count -> (timer? timer_rearm) -> gic_eoi
//   restore x0-x28, restore interrupted SP + x9/x29/x30, eret

.equ IRQ_STACK_SIZE, 4096

.section .bss
.align 12
irq_stack_base:
    .skip IRQ_STACK_SIZE
irq_stack_top:

.align 8
// Interrupted SP saved across the stack switch. IRQs are masked for the whole
// handler and this is a single-core bring-up, so a plain global is enough.
irq_saved_sp:
    .zero 8

.align 8
.global g_irq_counter
g_irq_counter:
    .zero 8

.section .text
.align 4
.global irq_handler
.type irq_handler, @function
irq_handler:
    // ---- switch to the dedicated IRQ stack ----
    // All general-purpose registers belong to the interrupted task. Save the
    // three we need as scratch on its stack first: x29/x30, plus x9 (the
    // register later used to compute the interrupted SP).
    stp x29, x30, [sp, #-16]!        // [sp] = x29, [sp+8] = x30
    str x9, [sp, #-16]!              // [sp] = x9  (frame base = old_sp - 32)

    mov x29, sp                      // x29 = task frame base
    adrp x30, irq_saved_sp
    add x30, x30, :lo12:irq_saved_sp
    str x29, [x30]                   // remember the interrupted SP

    adrp x30, irq_stack_top
    add x30, x30, :lo12:irq_stack_top
    mov sp, x30                      // switch to the dedicated IRQ stack

    // ---- save the full interrupted context (x0-x28) ----
    stp x0, x1, [sp, #-16]!
    stp x2, x3, [sp, #-16]!
    stp x4, x5, [sp, #-16]!
    stp x6, x7, [sp, #-16]!
    stp x8, x9, [sp, #-16]!
    stp x10, x11, [sp, #-16]!
    stp x12, x13, [sp, #-16]!
    stp x14, x15, [sp, #-16]!
    stp x16, x17, [sp, #-16]!
    stp x18, x19, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    str x28, [sp, #-16]!

    // ---- acknowledge and dispatch ----
    bl gic_ack                       // x0 = interrupt ID (GICC_IAR)
    mov x19, x0                      // x19 = raw IAR value (callee-saved)
    and w9, w19, #0x3ff              // extract INTID[9:0]
    cmp w9, #1020
    b.hs irq_skip_spurious           // 1020..1023 spurious: no counter, no EOIR

    adrp x10, g_irq_counter
    add x10, x10, :lo12:g_irq_counter
    ldr x11, [x10]
    add x11, x11, #1
    str x11, [x10]

    // Timer PPI via the board table (Phase 2): compare against
    // g_board_timer_ppi published by board_irq_init, the same runtime
    // pattern the UART arm below uses with g_uart_irq.
    adrp x10, g_board_timer_ppi
    add x10, x10, :lo12:g_board_timer_ppi
    ldr w10, [x10]
    cmp w9, w10                      // timer PPI (board table, 30)
    b.ne 2f
    // Re-arm before EOI: the generic timer is level-sensitive, so programming
    // the next compare value drops the line before we signal the GIC.
    bl timer_rearm
    bl timer_tick                    // g_tick_counter++
    bl tele_tick                     // per-task/idle CPU accounting (#181)
    bl sched_wake                    // SLEEPING -> READY when its tick is due
    b 1f
2:
    // UART RX (issue #22). The ID is platform-specific and stored by
    // uart_rx_init; g_uart_irq = 0 means RX is disabled.
    adrp x9, g_uart_irq
    add x9, x9, :lo12:g_uart_irq
    ldr x9, [x9]
    cbz x9, 1f
    and w10, w19, #0x3ff
    cmp w10, w9
    b.ne 1f
    bl uart_rx_irq

    // USB0 (SPI 73, #58). g_usb_irq holds the INTID (105) published
    // by usb_irq_init; 0 = disabled.
    adrp x9, g_usb_irq
    add x9, x9, :lo12:g_usb_irq
    ldr x9, [x9]
    cbz x9, irq_usb_done
    and w10, w19, #0x3ff
    cmp w10, w9
    b.ne irq_usb_done
    bl usb_irq_handler
irq_usb_done:
1:
    mov x0, x19
    bl gic_eoi
irq_skip_spurious:

    // ---- restore the full interrupted context ----
    ldr x28, [sp], #16
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x18, x19, [sp], #16
    ldp x16, x17, [sp], #16
    ldp x14, x15, [sp], #16
    ldp x12, x13, [sp], #16
    ldp x10, x11, [sp], #16
    ldp x8, x9, [sp], #16
    ldp x6, x7, [sp], #16
    ldp x4, x5, [sp], #16
    ldp x2, x3, [sp], #16
    ldp x0, x1, [sp], #16            // SP is back at irq_stack_top

    // Restore the interrupted SP, then x29/x30 and finally x9.
    // Frame layout at the task frame base: +0 x9, +16 x29, +24 x30.
    adrp x9, irq_saved_sp
    add x9, x9, :lo12:irq_saved_sp
    ldr x9, [x9]                     // x9 = task frame base (old_sp - 32)
    ldr x29, [x9, #16]               // interrupted x29
    ldr x30, [x9, #24]               // interrupted x30
    add x9, x9, #32                  // x9 = old_sp
    mov sp, x9                       // restore the interrupted stack pointer
    ldr x9, [sp, #-32]               // interrupted x9

    // ELR_EL1 / SPSR_EL1 are untouched from exception entry: return exactly to
    // the interrupted instruction with its original PSTATE.
    eret
.size irq_handler, . - irq_handler
