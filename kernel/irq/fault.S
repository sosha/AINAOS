// kernel/irq/fault.S — Fault handlers, frame capture, dispatch, guarded peek/poke.
//
// Entry points (reached from the vector table) save ESR/FAR/ELR/SPSR/SP/LR/FP
// into `fault_frame`, then call fault_dispatch to decode ESR_EL1 and print a
// diagnostic over UART. data_abort additionally supports guarded peek/poke:
// if the abort happened inside a peek/poke access it records the fault, loads a
// return code, advances ELR past the faulting instruction and erets back to the
// caller instead of panicking.
//
// All globals are reached via adrp+add (no direct symbol addressing).

.section .bss
.align 12
.global fault_frame
fault_frame:
    .skip 8 * 7           // esr, far, elr, spsr, sp, lr, fp

.align 8
.global g_fault_status
g_fault_status:
    .zero 8              // 0 = ok, 1 = last MMIO access faulted

.align 8
.global g_peek_poke_active
g_peek_poke_active:
    .zero 8              // 0 = idle, 1 = peek, 2 = poke

.align 8
.global g_peek_poke_fault_ret
g_peek_poke_fault_ret:
    .zero 8              // value returned in x0 when a peek/poke faults

.section .text

// ---- fault entry points -------------------------------------------------
// Each saves the frame then dispatches. data_abort may recover for peek/poke.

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
    // Recover if this abort happened inside a guarded peek/poke.
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    ldr x0, [x9]
    cbnz x0, 1f
    b panic
1:
    adrp x9, g_fault_status
    add x9, x9, :lo12:g_fault_status
    mov x10, #1
    str x10, [x9]                       // record fault
    adrp x9, g_peek_poke_fault_ret
    add x9, x9, :lo12:g_peek_poke_fault_ret
    ldr x0, [x9]                        // x0 = fault return code
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    str wzr, [x9]                       // clear active
    mrs x1, elr_el1
    add x1, x1, #4                      // skip faulting instruction
    msr elr_el1, x1
    eret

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

// ---- guarded peek / poke ------------------------------------------------
// peek(x1 = address) -> x0 = value, or 0 on fault
.global peek
.type peek, @function
peek:
    mov x0, #0                          // success default (overwritten by load)
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    mov x10, #1                         // active = 1 (peek)
    str x10, [x9]                       // mark peek in progress
    adrp x9, g_peek_poke_fault_ret
    add x9, x9, :lo12:g_peek_poke_fault_ret
    mov x10, #0
    str x10, [x9]                       // on fault, return 0
    ldr x0, [x1]                     // may fault -> data_abort recovers
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    str wzr, [x9]                       // clear active
    ret

.global poke
.type poke, @function
poke:
    mov x0, #0                          // success default
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    mov x10, #2                         // active = 2 (poke)
    str x10, [x9]                       // mark poke in progress
    adrp x9, g_peek_poke_fault_ret
    add x9, x9, :lo12:g_peek_poke_fault_ret
    mov x10, #1
    str x10, [x9]                       // on fault, return 1
    str x2, [x1]                     // may fault -> data_abort recovers
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    str wzr, [x9]                       // clear active
    mov x0, #0                       // success
    ret

// ---- fault_dispatch ---------------------------------------------------
.global fault_dispatch
.type fault_dispatch, @function
fault_dispatch:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adrp x0, fault_frame
    add x0, x0, :lo12:fault_frame
    ldr x1, [x0, #0]       // ESR
    lsr x2, x1, #26
    and x2, x2, #0x3f

    cmp x2, #0x15          // SVC
    b.eq dispatch_svc
    cmp x2, #0x24          // Data Abort
    b.eq dispatch_data_abort
    cmp x2, #0x20          // Instruction Abort
    b.eq dispatch_instr_abort
    cmp x2, #0x00          // Undefined / unknown
    b.eq dispatch_undef

    // Unknown EC
    adr x0, msg_unknown_ec
    bl uart_puts
    mov x0, x1
    bl uart_puthex
    adr x0, msg_newline
    bl uart_puts
    mov x0, #1
    adrp x9, g_fault_status
    add x9, x9, :lo12:g_fault_status
    str x0, [x9]
    b dispatch_done

dispatch_svc:
    adr x0, msg_svc
    bl uart_puts
    b dispatch_done

dispatch_data_abort:
    adr x0, msg_data_abort
    bl uart_puts
    adrp x9, fault_frame
    add x9, x9, :lo12:fault_frame
    ldr x1, [x9, #8]     // FAR
    bl uart_puthex
    adr x0, msg_newline
    bl uart_puts
    // If inside peek/poke, record fault and return via ELR fixup
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    ldr x0, [x9]
    cbnz x0, data_abort_peekpoke
    b dispatch_done

data_abort_peekpoke:
    adrp x9, g_fault_status
    add x9, x9, :lo12:g_fault_status
    mov x10, #1
    str x10, [x9]
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    str wzr, [x9]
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
    bl unwind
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
msg_unknown_svc:
    .asciz "FAULT: unknown SVC reason\r\n"