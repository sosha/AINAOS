// kernel/irq/unwind.S — Frame-pointer based stack unwinder for fault dumps.
//
// Walks the frame chain (FP -> previous FP -> ...) starting at the faulting
// context, printing each frame's LR (return address) via UART. Depth-limited.
//
// Convention: standard AAPCS64 frames. At [fp-8] = saved FP, at [fp] = saved
// LR. Entry to fault handlers is via branch from vector table, so the first
// unwind step starts from the current FP/LR of fault_dispatch itself.

    .section .text
    .global unwind
    .type unwind, @function
unwind:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adr x0, msg_unwind
    bl uart_puts

    // walk frames: start at current x29 (fault_dispatch frame ptr)
    mov x19, x29        // fp
    mov x20, x30        // lr (frame's return address)
    mov x21, #0         // depth counter

    mov x0, x20
    bl uart_puthex

    ldr x19, [x19, #-8]   // next fp (previous frame's fp)
    cbz x19, unwind_done   // NULL -> end of chain

    subs x21, x21, #1
    cmp x21, #32
    b.ge unwind_done

    ldr x20, [x19, #0]      // next lr
    mov x0, x20
    bl uart_puthex

    ldr x19, [x19, #-8]
    cbz x19, unwind_done

    subs x21, x21, #1
    cmp x21, #32
    b.ge unwind_done

    b unwind

unwind_done:
    adr x0, msg_unwind_end
    bl uart_puts
    ldp x29, x30, [sp], #16
    ret

    .section .rodata
msg_unwind:
    .asciz "STACK:"
msg_unwind_end:
    .asciz "\r\n"
