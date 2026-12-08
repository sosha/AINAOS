// kernel/irq/unwind.S — symbolised stack dump for fault diagnostics.
//
// Issue #21 [P2-02].
//
// Frame 0 is the faulting PC (ELR_EL1), which is always reliable. Frames 1..N
// come from the AAPCS64 frame-pointer chain saved in fault_frame:
//
//   stp x29, x30, [sp, #-16]!
//   mov x29, sp
//   [x29]     = caller's x29
//   [x29+8]   = return address (caller's PC)
//
// Every pointer is validated before it is dereferenced: 16-byte aligned,
// strictly increasing, inside RAM. A bad chain stops the walk instead of
// faulting (and the fault entry's nested guard catches the rest).

.equ FF_ELR, 16
.equ FF_FP,  48

.equ UNWIND_MAX_DEPTH, 24
.equ RAM_BASE,  0x40000000
.equ VA_LIMIT,  0x8000000000

.section .text
.global unwind
.type unwind, @function
unwind:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    adrp x19, fault_frame
    add x19, x19, :lo12:fault_frame
    ldr x21, [x19, #FF_ELR]        // x21 = faulting PC
    ldr x19, [x19, #FF_FP]         // x19 = faulting FP
    mov x20, #0                    // x20 = previous FP (monotonic check)
    mov x22, #1                    // x22 = frame number (1 = first caller)

    adr x0, msg_stack
    bl uart_puts

    // Frame 0: the faulting instruction.
    adr x0, msg_pc
    bl uart_puts
    mov x0, x21
    bl symbolize
    adr x0, msg_crlf
    bl uart_puts

unwind_loop:
    cbz x19, unwind_done
    cmp x22, #UNWIND_MAX_DEPTH
    b.ge unwind_done

    tst x19, #0xf                  // must be 16-byte aligned
    b.ne unwind_done
    cmp x19, x20                   // must strictly increase
    b.ls unwind_done
    movz x9, #0x4000, lsl #16      // >= RAM base
    cmp x19, x9
    b.lo unwind_done
    movz x9, #0x0080, lsl #32      // < 39-bit VA limit
    cmp x19, x9
    b.hs unwind_done

    ldr x21, [x19, #8]             // caller's PC (saved LR)
    cbz x21, unwind_done

    adr x0, msg_hash
    bl uart_puts
    mov x0, x22
    bl uart_puthex_min
    adr x0, msg_space
    bl uart_puts
    mov x0, x21
    bl symbolize
    adr x0, msg_crlf
    bl uart_puts

    mov x20, x19                   // previous = current
    ldr x19, [x19]                 // next = [fp]
    add x22, x22, #1
    b unwind_loop

unwind_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_stack:
    .asciz "STACK:\r\n"
msg_pc:
    .asciz "  pc   "
msg_hash:
    .asciz "  #"
msg_space:
    .asciz "  "
msg_crlf:
    .asciz "\r\n"
