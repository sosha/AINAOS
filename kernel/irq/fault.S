// kernel/irq/fault.S — Fault handlers with ESR/FAR/ELR/SPSR capture.
//
// Each handler saves the fault frame into a per-CPU buffer, then calls
// fault_dispatch which decodes ESR_EL1 and prints a diagnostic via UART.
// For now we still end in panic(); later the dispatcher will return to
// the faulting context for SVC or kill the task for user faults.
//
// Layout of the fault frame (saved in .bss):
//   struct fault_frame {
//       uint64_t esr;
//       uint64_t far;
//       uint64_t elr;
//       uint64_t spsr;
//       uint64_t sp;       // stack pointer at entry
//       uint64_t lr;       // x30 at entry
//       uint64_t fp;       // x29 at entry
//   };
//
// Only one CPU (CPU0) in Phase 2; no per-CPU array yet.

.section .bss
.align 12
.global fault_frame
fault_frame:
    .skip 8 * 7           // 7 x uint64_t

.section .text
.global fault_svc
.type fault_svc, @function
fault_svc:
    mrs x1, esr_el1
    mrs x2, far_el1
    mrs x3, elr_el1
    mrs x4, spsr_el1
    mov x5, sp
    mov x6, x30
    mov x7, x29
    bl save_fault_frame
    bl fault_dispatch
    b panic

.global data_abort
.type data_abort, @function
data_abort:
    mrs x1, esr_el1
    mrs x2, far_el1
    mrs x3, elr_el1
    mrs x4, spsr_el1
    mov x5, sp
    mov x6, x30
    mov x7, x29
    bl save_fault_frame
    bl fault_dispatch
    b panic

.global instruction_abort
.type instruction_abort, @function
instruction_abort:
    mrs x1, esr_el1
    mrs x2, far_el1
    mrs x3, elr_el1
    mrs x4, spsr_el1
    mov x5, sp
    mov x6, x30
    mov x7, x29
    bl save_fault_frame
    bl fault_dispatch
    b panic

.global undefined_instr
.type undefined_instr, @function
undefined_instr:
    mrs x1, esr_el1
    mrs x2, far_el1
    mrs x3, elr_el1
    mrs x4, spsr_el1
    mov x5, sp
    mov x6, x30
    mov x7, x29
    bl save_fault_frame
    bl fault_dispatch
    b panic

// save_fault_frame(x1=esr, x2=far, x3=elr, x4=spsr, x5=sp, x6=lr, x7=fp)
.global save_fault_frame
.type save_fault_frame, @function
save_fault_frame:
    adrp x0, fault_frame
    add x0, x0, :lo12:fault_frame
    str x1, [x0, #0]
    str x2, [x0, #8]
    str x3, [x0, #16]
    str x4, [x0, #24]
    str x5, [x0, #32]
    str x6, [x0, #40]
    str x7, [x0, #48]
    ret

// fault_dispatch — decode ESR_EL1 EC field, print via UART, then return
.global fault_dispatch
.type fault_dispatch, @function
fault_dispatch:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Load saved ESR
    adrp x0, fault_frame
    add x0, x0, :lo12:fault_frame
    ldr x1, [x0, #0]       // x1 = ESR

    // Extract EC (bits 31:26)
    lsr x2, x1, #26
    and x2, x2, #0x3f

    // Route by EC
    cmp x2, #0x15          // EC = 0x15: SVC (AArch64)
    b.eq dispatch_svc
    cmp x2, #0x24          // EC = 0x24: Data Abort (current EL)
    b.eq dispatch_data_abort
    cmp x2, #0x20          // EC = 0x20: Instruction Abort (current EL)
    b.eq dispatch_instr_abort
    cmp x2, #0x00          // EC = 0x00: Unknown / UNDEFINED
    b.eq dispatch_undef

    // Unknown EC — print generic message
    adr x0, msg_unknown_ec
    bl uart_puts
    mov x0, x1
    bl uart_puthex
    adr x0, msg_newline
    bl uart_puts
    b dispatch_done

    // Stack dump via unwind (walks FP chain from this handler)
    bl unwind
    b dispatch_done

dispatch_svc:
    adr x0, msg_svc
    bl uart_puts
    b dispatch_done

dispatch_data_abort:
    adr x0, msg_data_abort
    bl uart_puts
    // Print FAR (fault address)
    adrp x1, fault_frame
    add x1, x1, :lo12:fault_frame
    ldr x1, [x1, #8]
    bl uart_puthex
    adr x0, msg_newline
    bl uart_puts
    b dispatch_done

dispatch_instr_abort:
    adr x0, msg_instr_abort
    bl uart_puts
    b dispatch_done

dispatch_undef:
    adr x0, msg_undef
    bl uart_puts
    b dispatch_done

dispatch_done:
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_unknown_ec:
    .asciz "FAULT: unknown EC = 0x"
msg_svc:
    .asciz "FAULT: SVC (syscall)\r\n"
msg_data_abort:
    .asciz "FAULT: Data Abort, FAR = 0x"
msg_instr_abort:
    .asciz "FAULT: Instruction Abort\r\n"
msg_undef:
    .asciz "FAULT: Undefined Instruction\r\n"
msg_newline:
    .asciz "\r\n"