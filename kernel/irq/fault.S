// kernel/irq/fault.S — synchronous exception entry, ESR decoding, guarded
// peek/poke, and the fault diagnostic.
//
// Issue #21 [P2-02].
//
// Flow:
//   vector slot (sync) -> fault_entry
//     save ESR/FAR/ELR/SPSR/SP/LR/FP (+x19/x20 for recovery) into fault_frame
//     nested-fault guard: a second fault while handling one halts, never recurses
//     if this is a data abort inside peek/poke: fix ELR, return through eret
//     otherwise: fault_describe (EC + ISS) -> registers -> unwind -> panic
//
// The old per-class entry points (fault_svc, data_abort, ...) are gone: the
// vector table now has one synchronous entry and the EC in ESR selects the
// message. That removes the class of bug where a vector called fault_dispatch
// without ever populating fault_frame.
//
// All globals are reached via adrp+add (no direct symbol addressing).

// fault_frame layout (bytes):
//   0   ESR_EL1
//   8   FAR_EL1
//   16  ELR_EL1        (faulting PC)
//   24  SPSR_EL1
//   32  SP at the fault (SP_EL1 for EL1h, SP_EL0 for EL0/EL1t)
//   40  LR (x30) at the fault
//   48  FP (x29) at the fault
//   56  x19 at the fault   (needed to recover peek/poke without corrupting it)
//   64  x20 at the fault
.equ FF_ESR,  0
.equ FF_FAR,  8
.equ FF_ELR,  16
.equ FF_SPSR, 24
.equ FF_SP,   32
.equ FF_LR,   40
.equ FF_FP,   48
.equ FF_X19,  56
.equ FF_X20,  64
.equ FF_SIZE, 72

.section .bss
.align 12
.global fault_frame
fault_frame:
    .skip FF_SIZE

.align 8
.global g_fault_status
g_fault_status:
    .zero 8              // 0 = ok, 1 = a fault has been taken

.align 8
.global g_peek_poke_active
g_peek_poke_active:
    .zero 8              // 0 = idle, 1 = peek, 2 = poke

.align 8
.global g_peek_poke_fault_ret
g_peek_poke_fault_ret:
    .zero 8              // x0 value returned when a peek/poke faults

.align 8
g_fault_busy:
    .zero 8              // 1 while a fault is being reported

.align 8
g_nested_reported:
    .zero 8              // ensures the nested-fault message prints once

.section .text

// ---- synchronous exception entry ---------------------------------------
// Reached from every synchronous vector slot (current EL SP0/SPx and lower
// EL AArch64). IRQs are already masked by the exception entry.
.global fault_entry
.type fault_entry, @function
fault_entry:
    // Pick the stack pointer that belongs to the faulting context. EL1h uses
    // SP_EL1; EL0t and EL1t use SP_EL0.
    mrs x4, spsr_el1
    and w9, w4, #0xf
    cmp w9, #5
    b.eq 1f
    mrs x5, sp_el0
    b 2f
1:
    mov x5, sp
2:
    mrs x1, esr_el1
    mrs x2, far_el1
    mrs x3, elr_el1
    mov x6, x30
    mov x7, x29
    bl save_fault_frame

    // Nested-fault guard: if we are already reporting a fault, the dump itself
    // faulted (bad frame pointer, dead UART). Print once and halt.
    adrp x9, g_fault_busy
    add x9, x9, :lo12:g_fault_busy
    ldr x10, [x9]
    cbnz x10, fault_nested
    mov x10, #1
    str x10, [x9]

    // Guarded peek/poke recovery: a data abort from the current EL while a
    // guarded access is active is not a panic. Skip the faulting load/store,
    // return the recorded error code in x0, and eret back into peek/poke.
    adrp x19, fault_frame
    add x19, x19, :lo12:fault_frame
    ldr x1, [x19, #FF_ESR]
    lsr x2, x1, #26
    and x2, x2, #0x3f
    cmp x2, #0x25                  // data abort, same EL
    b.ne 3f
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    ldr x10, [x9]
    cbnz x10, fault_recover
3:
    bl fault_dispatch
    // Classify the ESR exception class for the coded panic (#18):
    // P01 data abort (EC 0x24/0x25), P02 instruction abort (0x20/0x21),
    // P03 undefined instruction (0x00), P05 everything else. x19 still
    // holds fault_frame (fault_dispatch saves/restores x19).
    ldr x0, [x19, #FF_ESR]
    lsr x0, x0, #26
    and w0, w0, #0x3f
    cmp w0, #0x24                  // data abort, lower EL
    b.eq 4f
    cmp w0, #0x25                  // data abort, current EL
    b.eq 4f
    cmp w0, #0x20                  // instruction abort, lower EL
    b.eq 5f
    cmp w0, #0x21                  // instruction abort, current EL
    b.eq 5f
    cbnz w0, 6f
    mov w0, #3                     // EC 0x00: undefined instruction (P03)
    b panic
4:
    mov w0, #1                     // P01 data abort
    b panic
5:
    mov w0, #2                     // P02 instruction abort
    b panic
6:
    mov w0, #5                     // P05 other synchronous fault
    b panic

// A fault inside the fault reporter. Do not recurse; report once, then park.
fault_nested:
    adrp x9, g_nested_reported
    add x9, x9, :lo12:g_nested_reported
    ldr x10, [x9]
    cbnz x10, 1f
    mov x10, #1
    str x10, [x9]
    adr x0, msg_nested
    bl uart_puts
    // Blink P08 forever via the coded-panic loop (#18). Direct branch to
    // panic_blink (not panic) so the banner is not reprinted mid-cascade.
    mov w0, #8
    b panic_blink

// Return from a guarded peek/poke that faulted.
fault_recover:
    mov x0, x19
    bl fault_log_frame

    adrp x9, g_fault_status
    add x9, x9, :lo12:g_fault_status
    mov x10, #1
    str x10, [x9]
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    str wzr, [x9]

    adrp x9, g_peek_poke_fault_ret
    add x9, x9, :lo12:g_peek_poke_fault_ret
    ldr x0, [x9]                   // x0 = peek/poke error code

    // Restore the faulting context exactly, then skip the faulting access.
    ldr x9, [x19, #FF_SP]
    mov sp, x9
    ldr x30, [x19, #FF_LR]
    ldr x29, [x19, #FF_FP]
    ldr x20, [x19, #FF_X20]        // restore x20 before x19 loses the base
    ldr x19, [x19, #FF_X19]

    mrs x1, elr_el1
    add x1, x1, #4
    msr elr_el1, x1
    adrp x9, g_fault_busy
    add x9, x9, :lo12:g_fault_busy
    str wzr, [x9]
    eret

// Persist the ESR/FAR/ELR triplet for a saved synchronous fault frame.
fault_log_frame:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    ldr x1, [x19, #FF_ESR]
    adr x0, msg_f_esr
    bl tp_log_hex
    ldr x1, [x19, #FF_FAR]
    adr x0, msg_f_far
    bl tp_log_hex
    ldr x1, [x19, #FF_ELR]
    adr x0, msg_f_elr
    bl tp_log_hex
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// save_fault_frame(x1=esr, x2=far, x3=elr, x4=spsr, x5=sp, x6=lr, x7=fp)
.global save_fault_frame
.type save_fault_frame, @function
save_fault_frame:
    adrp x0, fault_frame
    add x0, x0, :lo12:fault_frame
    str x1, [x0, #FF_ESR]
    str x2, [x0, #FF_FAR]
    str x3, [x0, #FF_ELR]
    str x4, [x0, #FF_SPSR]
    str x5, [x0, #FF_SP]
    str x6, [x0, #FF_LR]
    str x7, [x0, #FF_FP]
    str x19, [x0, #FF_X19]
    str x20, [x0, #FF_X20]
    ret

// ---- guarded peek / poke ------------------------------------------------
// peek(x1 = address) -> x0 = value, or 0 on fault
.global peek
.type peek, @function
peek:
    mov x0, #0
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    mov x10, #1
    str x10, [x9]
    adrp x9, g_peek_poke_fault_ret
    add x9, x9, :lo12:g_peek_poke_fault_ret
    str xzr, [x9]
    ldr x0, [x1]                   // may fault -> fault_recover
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    str wzr, [x9]
    ret

// peek32(x1 = address) -> w0 = 32-bit value, or 0 on fault (check g_fault_status)
.global peek32
.type peek32, @function
peek32:
    mov x0, #0
    adrp x9, g_fault_status
    add x9, x9, :lo12:g_fault_status
    str xzr, [x9]
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    mov x10, #1
    str x10, [x9]
    adrp x9, g_peek_poke_fault_ret
    add x9, x9, :lo12:g_peek_poke_fault_ret
    str xzr, [x9]
    ldr w0, [x1]                   // may fault -> fault_recover
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    str wzr, [x9]
    ret

// poke(x1 = address, x2 = value) -> x0 = 0 on success, 1 on fault
.global poke
.type poke, @function
poke:
    mov x0, #0
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    mov x10, #2
    str x10, [x9]
    adrp x9, g_peek_poke_fault_ret
    add x9, x9, :lo12:g_peek_poke_fault_ret
    mov x10, #1
    str x10, [x9]
    str x2, [x1]                   // may fault -> fault_recover returns 1
    adrp x9, g_peek_poke_active
    add x9, x9, :lo12:g_peek_poke_active
    str wzr, [x9]
    ret

// ---- fault_dispatch -----------------------------------------------------
.global fault_dispatch
.type fault_dispatch, @function
fault_dispatch:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adrp x19, fault_frame
    add x19, x19, :lo12:fault_frame

    // Persist fault context before the panic path, when UART may be dead.
    mov x0, x19
    bl fault_log_frame

    ldr x0, [x19, #FF_ESR]
    bl fault_describe              // "ESR 0x...: <class> <detail>"

    adr x0, msg_far
    bl uart_puts
    ldr x0, [x19, #FF_FAR]
    bl uart_puthex

    adr x0, msg_elr
    bl uart_puts
    ldr x0, [x19, #FF_ELR]
    bl uart_puthex

    adr x0, msg_spsr
    bl uart_puts
    ldr x0, [x19, #FF_SPSR]
    bl uart_puthex

    adr x0, msg_crlf
    bl uart_puts

    bl unwind

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fault_describe(x0 = ESR) -> prints one decoded line.
.global fault_describe
.type fault_describe, @function
fault_describe:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0

    adr x0, msg_esr
    bl uart_puts
    mov x0, x19
    bl uart_puthex

    adr x0, msg_colon
    bl uart_puts

    lsr x20, x19, #26
    and x20, x20, #0x3f
    mov w0, w20
    bl fault_ec_name
    bl uart_puts

    adr x0, msg_space
    bl uart_puts

    cmp x20, #0x24
    b.eq describe_data
    cmp x20, #0x25
    b.eq describe_data
    cmp x20, #0x20
    b.eq describe_instr
    cmp x20, #0x21
    b.eq describe_instr
    cmp x20, #0x15
    b.eq describe_svc
    b describe_done

describe_data:
    tst w19, #0x40                 // ISS.WnR
    adr x0, msg_write
    b.ne 1f
    adr x0, msg_read
1:
    bl uart_puts
    and w0, w19, #0x3f             // DFSC
    bl fault_fsc_name              // x0 = name, x1 = level (-1 = none)
    mov x20, x1
    bl uart_puts
    b describe_level

describe_instr:
    and w0, w19, #0x3f             // IFSC
    bl fault_fsc_name
    mov x20, x1
    bl uart_puts
    b describe_level

describe_svc:
    adr x0, msg_imm
    bl uart_puts
    and w0, w19, #0xffff
    bl uart_puthex_min
    b describe_done

describe_level:
    cmn x20, #1
    b.eq describe_done
    adr x0, msg_level
    bl uart_puts
    add w1, w20, #48
    bl uart_putc

describe_done:
    adr x0, msg_crlf
    bl uart_puts
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fault_ec_name(w0 = EC) -> x0 = name string
.global fault_ec_name
.type fault_ec_name, @function
fault_ec_name:
    cmp w0, #0x00
    b.eq 1f
    cmp w0, #0x07
    b.eq 2f
    cmp w0, #0x0e
    b.eq 3f
    cmp w0, #0x11
    b.eq 4f
    cmp w0, #0x15
    b.eq 5f
    cmp w0, #0x18
    b.eq 6f
    cmp w0, #0x20
    b.eq 7f
    cmp w0, #0x21
    b.eq 8f
    cmp w0, #0x22
    b.eq 9f
    cmp w0, #0x24
    b.eq 10f
    cmp w0, #0x25
    b.eq 11f
    cmp w0, #0x26
    b.eq 12f
    cmp w0, #0x3c
    b.eq 13f
    adr x0, msg_ec_unknown
    ret
1:
    adr x0, msg_ec_undef
    ret
2:
    adr x0, msg_ec_fpsimd
    ret
3:
    adr x0, msg_ec_illegal
    ret
4:
    adr x0, msg_ec_svc32
    ret
5:
    adr x0, msg_ec_svc64
    ret
6:
    adr x0, msg_ec_msr
    ret
7:
    adr x0, msg_ec_iabt_lower
    ret
8:
    adr x0, msg_ec_iabt_same
    ret
9:
    adr x0, msg_ec_pc_align
    ret
10:
    adr x0, msg_ec_dabt_lower
    ret
11:
    adr x0, msg_ec_dabt_same
    ret
12:
    adr x0, msg_ec_sp_align
    ret
13:
    adr x0, msg_ec_brk
    ret

// fault_fsc_name(w0 = DFSC/IFSC) -> x0 = name, x1 = level (-1 = none)
.global fault_fsc_name
.type fault_fsc_name, @function
fault_fsc_name:
    and w2, w0, #0x3c
    cmp w2, #0x04
    b.eq fsc_translation
    cmp w2, #0x08
    b.eq fsc_access
    cmp w2, #0x0c
    b.eq fsc_permission
    cmp w0, #0x00
    b.eq fsc_address_size
    cmp w0, #0x21
    b.eq fsc_alignment
    and w2, w0, #0x3c
    cmp w2, #0x10
    b.eq fsc_external
    cmp w2, #0x14
    b.eq fsc_external_walk
    adr x0, msg_fsc_unknown
    mov x1, #-1
    ret
fsc_translation:
    and w1, w0, #3
    adr x0, msg_translation
    ret
fsc_access:
    and w1, w0, #3
    adr x0, msg_access_flag
    ret
fsc_permission:
    and w1, w0, #3
    adr x0, msg_permission
    ret
fsc_address_size:
    mov w1, #0
    adr x0, msg_address_size
    ret
fsc_alignment:
    mov x1, #-1
    adr x0, msg_alignment
    ret
fsc_external:
    mov x1, #-1
    adr x0, msg_external
    ret
fsc_external_walk:
    mov x1, #-1
    adr x0, msg_external_walk
    ret

.section .rodata
msg_nested:
    .asciz "FAULT: nested fault while reporting, halting\r\n"
msg_f_esr:
    .asciz "FESR="
msg_f_far:
    .asciz "FFAR="
msg_f_elr:
    .asciz "FELR="
msg_esr:
    .asciz "ESR 0x"
msg_colon:
    .asciz ": "
msg_far:
    .asciz "  FAR  0x"
msg_elr:
    .asciz "  ELR  0x"
msg_spsr:
    .asciz "  SPSR 0x"
msg_crlf:
    .asciz "\r\n"
msg_read:
    .asciz "read "
msg_write:
    .asciz "write "
msg_level:
    .asciz " level "
msg_imm:
    .asciz "#0x"
msg_space:
    .asciz " "

msg_ec_unknown:
    .asciz "unknown exception"
msg_ec_undef:
    .asciz "undefined instruction"
msg_ec_fpsimd:
    .asciz "FP/SIMD trap"
msg_ec_illegal:
    .asciz "illegal execution state"
msg_ec_svc32:
    .asciz "SVC (AArch32)"
msg_ec_svc64:
    .asciz "SVC (AArch64)"
msg_ec_msr:
    .asciz "trapped MSR/MRS"
msg_ec_iabt_lower:
    .asciz "instruction abort (lower EL)"
msg_ec_iabt_same:
    .asciz "instruction abort (same EL)"
msg_ec_pc_align:
    .asciz "PC alignment fault"
msg_ec_dabt_lower:
    .asciz "data abort (lower EL)"
msg_ec_dabt_same:
    .asciz "data abort (same EL)"
msg_ec_sp_align:
    .asciz "SP alignment fault"
msg_ec_brk:
    .asciz "BRK breakpoint"

msg_translation:
    .asciz "translation fault"
msg_access_flag:
    .asciz "access flag fault"
msg_permission:
    .asciz "permission fault"
msg_address_size:
    .asciz "address size fault"
msg_alignment:
    .asciz "alignment fault"
msg_external:
    .asciz "synchronous external abort"
msg_external_walk:
    .asciz "external abort on translation walk"
msg_fsc_unknown:
    .asciz "unknown fault status"
