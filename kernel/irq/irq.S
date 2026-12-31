// kernel/irq/irq.S — AArch64 IRQ dispatcher (EL1, GIC-400).
//
// Entry is vector slot 5 (offset 0x280, IRQ from current EL SPx). The hardware
// has already saved the interrupted PC/PSTATE in ELR_EL1/SPSR_EL1 and masked
// IRQs (PSTATE.I = 1), so the handler runs with IRQs disabled and cannot nest.
//
// IRQs save the complete interrupted context on the current task's kernel
// stack. Timer preemption is enabled for EL0 tasks: after EOI, task_yield can
// suspend this handler on that task's stack and resume it later, where the
// handler restores the frame and eret's. Kernel EL1 code stays cooperative so
// shared kernel/driver operations are not interrupted by a task switch.
//
// Flow:
//   save x0-x30, q0-q31 and FP status on the interrupted task stack
//   gic_ack -> count -> (timer? timer_rearm) -> gic_eoi
//   restore x0-x30, eret

.equ IRQ_FRAME_SIZE, 800
.section .bss
.align 8
.global g_irq_counter
g_irq_counter:
    .zero 8

.section .text
.align 4
.global irq_handler
.type irq_handler, @function
irq_handler:
    // Keep each frame with its task. That lets a timer handler suspend here
    // through task_yield without retaining a pointer into a shared IRQ stack.
    sub sp, sp, #IRQ_FRAME_SIZE
    stp x0,  x1,  [sp, #0]
    stp x2,  x3,  [sp, #16]
    stp x4,  x5,  [sp, #32]
    stp x6,  x7,  [sp, #48]
    stp x8,  x9,  [sp, #64]
    stp x10, x11, [sp, #80]
    stp x12, x13, [sp, #96]
    stp x14, x15, [sp, #112]
    stp x16, x17, [sp, #128]
    stp x18, x19, [sp, #144]
    stp x20, x21, [sp, #160]
    stp x22, x23, [sp, #176]
    stp x24, x25, [sp, #192]
    stp x26, x27, [sp, #208]
    stp x28, x29, [sp, #224]
    str x30, [sp, #240]
    stp q0,  q1,  [sp, #256]
    stp q2,  q3,  [sp, #288]
    stp q4,  q5,  [sp, #320]
    stp q6,  q7,  [sp, #352]
    stp q8,  q9,  [sp, #384]
    stp q10, q11, [sp, #416]
    stp q12, q13, [sp, #448]
    stp q14, q15, [sp, #480]
    stp q16, q17, [sp, #512]
    stp q18, q19, [sp, #544]
    stp q20, q21, [sp, #576]
    stp q22, q23, [sp, #608]
    stp q24, q25, [sp, #640]
    stp q26, q27, [sp, #672]
    stp q28, q29, [sp, #704]
    stp q30, q31, [sp, #736]
    mrs x9, fpsr
    str w9, [sp, #768]
    mrs x9, fpcr
    str w9, [sp, #772]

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
    // Only user-mode execution is preempted for now. Kernel code and drivers
    // still use the cooperative path so their shared critical sections remain
    // atomic with respect to task switches.
    mrs x10, spsr_el1
    and w10, w10, #0xF               // EL0t == 0
    cbnz w10, irq_timer_no_preempt
    bl sched_timer_preempt_check
    cbz x0, irq_timer_no_preempt
    // Complete this GIC transaction before task_yield restores another task's
    // interrupt mask. Its exception frame remains on this task's stack.
    mov x0, x19
    bl gic_eoi
    bl task_yield
    b irq_post_eoi
irq_timer_no_preempt:
    b 1f
2:
    // UART RX (issue #22). The ID is platform-specific and stored by
    // uart_rx_init; g_uart_irq = 0 means RX is disabled.
    and w10, w19, #0x3ff
    adrp x9, g_uart_irq
    add x9, x9, :lo12:g_uart_irq
    ldr x9, [x9]
    cbz x9, irq_check_usb0
    cmp w10, w9
    b.ne irq_check_usb0
    bl uart_rx_irq
    b irq_eoi_common

irq_check_usb0:
    // USB0 (SPI 73, #58). g_usb_irq holds the INTID (105) published
    // by usb_irq_init; 0 = disabled.
    and w10, w19, #0x3ff
    adrp x9, g_usb_irq
    add x9, x9, :lo12:g_usb_irq
    ldr x9, [x9]
    cbz x9, irq_usb_mu3d
    cmp w10, w9
    b.ne irq_usb_mu3d
    bl usb_irq_handler
    b irq_eoi_common

irq_usb_mu3d:
    // MU3D SSUSB (SPI 122 -> INTID 154). Keep its top half separate:
    // it drains and latches controller status without running CDC service in
    // IRQ context.
    and w10, w19, #0x3ff
    adrp x9, g_mu3d_usb_irq
    add x9, x9, :lo12:g_mu3d_usb_irq
    ldr x9, [x9]
    cbz x9, irq_check_msdc
    cmp w10, w9
    b.ne irq_check_msdc
    bl usb_mu3d_irq_handler
    b irq_eoi_common

irq_check_msdc:
    // MSDC0 data/DMA completion (stock MT6795 DT SPI 79 -> INTID 111).
    and w10, w19, #0x3ff
    cmp w10, #111
    b.ne 1f
    bl mmc_irq_handler
1:
irq_eoi_common:
    mov x0, x19
    bl gic_eoi
irq_post_eoi:
irq_skip_spurious:

    // Restore the complete interrupted register frame. ELR/SPSR remain in
    // the exception registers belonging to this suspended IRQ invocation.
    ldp q0,  q1,  [sp, #256]
    ldp q2,  q3,  [sp, #288]
    ldp q4,  q5,  [sp, #320]
    ldp q6,  q7,  [sp, #352]
    ldp q8,  q9,  [sp, #384]
    ldp q10, q11, [sp, #416]
    ldp q12, q13, [sp, #448]
    ldp q14, q15, [sp, #480]
    ldp q16, q17, [sp, #512]
    ldp q18, q19, [sp, #544]
    ldp q20, q21, [sp, #576]
    ldp q22, q23, [sp, #608]
    ldp q24, q25, [sp, #640]
    ldp q26, q27, [sp, #672]
    ldp q28, q29, [sp, #704]
    ldp q30, q31, [sp, #736]
    ldr w9, [sp, #768]
    msr fpsr, x9
    ldr w9, [sp, #772]
    msr fpcr, x9
    ldp x0,  x1,  [sp, #0]
    ldp x2,  x3,  [sp, #16]
    ldp x4,  x5,  [sp, #32]
    ldp x6,  x7,  [sp, #48]
    ldp x8,  x9,  [sp, #64]
    ldp x10, x11, [sp, #80]
    ldp x12, x13, [sp, #96]
    ldp x14, x15, [sp, #112]
    ldp x16, x17, [sp, #128]
    ldp x18, x19, [sp, #144]
    ldp x20, x21, [sp, #160]
    ldp x22, x23, [sp, #176]
    ldp x24, x25, [sp, #192]
    ldp x26, x27, [sp, #208]
    ldp x28, x29, [sp, #224]
    ldr x30, [sp, #240]
    add sp, sp, #IRQ_FRAME_SIZE

    // ELR_EL1 / SPSR_EL1 are untouched from exception entry: return exactly to
    // the interrupted instruction with its original PSTATE.
    eret
.size irq_handler, . - irq_handler
