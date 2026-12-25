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
//   save x29/x30/x9/x10 on the interrupted stack, switch to per-CPU irq_stack
//   save x0-x28 on irq_stack
//   gic_ack -> count -> (timer? timer_rearm) -> gic_eoi
//   restore x0-x28, restore interrupted SP + x9/x10/x29/x30, eret

.equ IRQ_STACK_SIZE, 4096

.section .bss
.align 12
// One dedicated IRQ stack per CPU (indexed by MPIDR aff0), so concurrent
// timer IPIs on multiple cores never share a handler stack (#182).
irq_stack_base:
    .skip IRQ_STACK_SIZE * 8
irq_stack_top:

.align 8
// Interrupted SP saved across the stack switch, per CPU.
irq_saved_sp:
    .zero 8 * 8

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
    // Save the full interrupted context on its stack first, including x9 and
    // x10 which we are about to use as scratch to select this CPU's IRQ stack.
    // Frame layout: +0 x9, +8 x10, +16 x29, +24 x30 (frame base = old_sp - 32).
    stp x29, x30, [sp, #-16]!
    stp x9, x10, [sp, #-16]!

    mov x29, sp                      // x29 = task frame base
    mrs x9, mpidr_el1
    and x9, x9, #0xff                // cpu id
    adrp x30, irq_saved_sp
    add x30, x30, :lo12:irq_saved_sp
    str x29, [x30, x9, lsl #3]       // remember the interrupted SP (per CPU)

    // per-CPU IRQ stack top = irq_stack_base + (cpu + 1) * IRQ_STACK_SIZE
    adrp x30, irq_stack_base
    add x30, x30, :lo12:irq_stack_base
    add x10, x9, #1
    lsl x10, x10, #12
    add x30, x30, x10
    mov sp, x30                      // switch to this CPU's IRQ stack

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

    // Atomic IRQ count (multi-core timer ticks race on a plain ldr/str).
    adrp x10, g_irq_counter
    add x10, x10, :lo12:g_irq_counter
1:
    ldxr x11, [x10]
    add x11, x11, #1
    stxr w12, x11, [x10]
    cbnz w12, 1b

    // SGI 0..15: inter-processor interrupt (#182). Mark this CPU for
    // rescheduling and account it; cooperative tasks pick it up at yield.
    cmp w9, #16
    b.hs irq_not_sgi
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    adrp x11, g_percpu_need_resched
    add x11, x11, :lo12:g_percpu_need_resched
    mov x12, #1
    str x12, [x11, x10, lsl #3]
    adrp x11, g_smp_ipi_count
    add x11, x11, :lo12:g_smp_ipi_count
2:
    ldxr x12, [x11]
    add x12, x12, #1
    stxr w13, x12, [x11]
    cbnz w13, 2b
    b irq_eoi_common
irq_not_sgi:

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
    b.ne irq_usb_mu3d
    bl usb_irq_handler
irq_usb_done:
irq_usb_mu3d:
    // MU3D SSUSB (SPI 122, #211/USB backend). Keep its top half separate:
    // it drains and latches controller status without running CDC service in
    // IRQ context.
    adrp x9, g_mu3d_usb_irq
    add x9, x9, :lo12:g_mu3d_usb_irq
    ldr x9, [x9]
    cbz x9, 1f
    and w10, w19, #0x3ff
    cmp w10, w9
    b.ne 1f
    bl usb_mu3d_irq_handler
1:
irq_eoi_common:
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

    // Restore the interrupted SP and the registers that the per-CPU stack
    // switch borrowed (x9/x10) or kept off the IRQ stack (x29/x30). x29/x30
    // are free scratch until the final loads from the task frame.
    mrs x29, mpidr_el1
    and x29, x29, #0xff
    adrp x30, irq_saved_sp
    add x30, x30, :lo12:irq_saved_sp
    ldr x29, [x30, x29, lsl #3]       // x29 = task frame base (old_sp - 32)
    ldr x9,  [x29, #0]                // interrupted x9
    ldr x10, [x29, #8]                // interrupted x10
    ldr x30, [x29, #24]               // interrupted x30
    add x29, x29, #32                 // old_sp
    mov sp, x29
    ldr x29, [sp, #-16]               // interrupted x29 (frame + 16)

    // ELR_EL1 / SPSR_EL1 are untouched from exception entry: return exactly to
    // the interrupted instruction with its original PSTATE.
    eret
.size irq_handler, . - irq_handler
