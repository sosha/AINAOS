// kernel/irq/unwind.S — Frame-pointer based stack unwinder for fault dumps.
//
// Walks the frame chain (FP -> previous FP -> ...) starting from the
// faulting context's saved x29 (stored at fault_frame + 48). Prints each
// frame's LR (return address) via UART. Depth-limited to 32 frames.
//
// AAPCS64 frame layout (standard):
//   stp x29, x30, [sp, #-16]!
//   mov x29, sp
//   [x29]     = previous x29 (caller's frame pointer)
//   [x29+8]   = return address (x30 / LR)

.section .text
.global unwind
.type unwind, @function
unwind:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adr x0, msg_unwind
    bl uart_puts

    // Start from the faulting context's saved fp (fault_frame + 48)
    adrp x19, fault_frame
    add x19, x19, :lo12:fault_frame
    ldr x19, [x19, #48]          // x19 = saved fp (faulting context)
    mov x20, #0                  // depth counter

unwind_loop:
    cbz x19, unwind_done         // NULL fp -> end of chain
    cmp x20, #32
    b.ge unwind_done             // depth limit

    ldr x21, [x19, #8]           // lr = return address
    mov x0, x21
    bl uart_puthex
    adr x0, msg_space
    bl uart_puts

    ldr x19, [x19]               // previous fp = [fp]
    add x20, x20, #1
    b unwind_loop

unwind_done:
    adr x0, msg_newline
    bl uart_puts
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_unwind:
    .asciz "STACK: "
msg_space:
    .asciz " "
msg_newline:
    .asciz "\r\n"