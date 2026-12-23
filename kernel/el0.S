// kernel/el0.S — EL0 synchronous-exception entry and the EL0 self-test setup.
//
// Issue #51 [P6-01].
//
// Vector slot 8 (synchronous exception from a lower EL, AArch64) points here.
// The hardware has already banked the user context in ELR_EL1/SPSR_EL1/SP_EL0
// and entered EL1h on SP_EL1, which is the running task's kernel stack.
//
//   SVC64 (EC 0x15)  -> save the full user register frame, dispatch, eret
//   any other EC     -> the user task took an unhandled fault: print a short
//                       diagnostic, mark the task EXITED and switch away.
//
// The second case is what enforces kernel-memory isolation: an EL0 load from a
// kernel address raises a data abort from a lower EL, and the task is killed
// instead of the kernel panicking.
//
// User register frame (F_* offsets, 288 bytes, 16-byte aligned):
//   +0   x0..x29 (pairs)     +240 x30
//   +248 ELR_EL1             +256 SPSR_EL1
//   +264 SP_EL0              +272 ESR_EL1

.equ F_X0,   0
.equ F_X1,   8
.equ F_X30,  240
.equ F_ELR,  248
.equ F_SPSR, 256
.equ F_SP0,  264
.equ F_ESR,  272
.equ F_SIZE, 288

.section .text
.align 4

.global el0_sync_entry
.type el0_sync_entry, @function
el0_sync_entry:
    // Save every user register and the banked exception state. Nothing may be
    // lost: a syscall may yield and another task will run before we return.
    sub sp, sp, #F_SIZE
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    stp x8, x9, [sp, #64]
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
    str x30, [sp, #F_X30]
    mrs x9, elr_el1
    str x9, [sp, #F_ELR]
    mrs x9, spsr_el1
    str x9, [sp, #F_SPSR]
    mrs x9, sp_el0
    str x9, [sp, #F_SP0]
    mrs x9, esr_el1
    str x9, [sp, #F_ESR]

    // EC = ESR[31:26]. 0x15 = SVC instruction executed at AArch64.
    ldr x9, [sp, #F_ESR]
    lsr x9, x9, #26
    and x9, x9, #0x3f
    cmp x9, #0x15
    b.eq el0_svc
    b el0_fault

el0_svc:
    // Let IRQs in while the kernel works: sleep/yield need the timer tick, and
    // the IRQ handler saves/restores the interrupted kernel context in full.
    msr daifclr, #2

    ldp x0, x1, [sp, #0]
    ldp x2, x3, [sp, #16]
    ldp x4, x5, [sp, #32]
    ldp x6, x7, [sp, #48]
    ldr x8, [sp, #64]                // syscall number
    bl syscall_dispatch

    // Mask IRQs again so the restore/eret window is atomic.
    msr daifset, #2
    str x0, [sp, #F_X0]              // return value

    // No ELR adjustment: for an SVC the hardware already recorded the address
    // of the following instruction (ARM ARM: preferred return address).

    // Restore the user context (x0 comes from the syscall result).
    ldr x0, [sp, #F_X0]
    ldp x2, x3, [sp, #16]
    ldp x4, x5, [sp, #32]
    ldp x6, x7, [sp, #48]
    ldp x8, x9, [sp, #64]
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
    ldr x30, [sp, #F_X30]
    ldr x1, [sp, #F_X1]

    ldr x9, [sp, #F_ELR]
    msr elr_el1, x9
    ldr x9, [sp, #F_SPSR]
    msr spsr_el1, x9
    ldr x9, [sp, #F_SP0]
    msr sp_el0, x9
    add sp, sp, #F_SIZE
    eret

// A fault from EL0 that is not an SVC. This includes data/instruction aborts
// caused by probing kernel memory, so it must never panic the kernel.
el0_fault:
    // Expdb fault record first (survives a freeze; UART may be dead).
    ldr x19, [sp, #F_ESR]
    mrs x20, far_el1
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x1, [x9, x10, lsl #3]
    adr x0, msg_el0_pid
    bl tp_log_hex
    adr x0, msg_el0_esrlog
    mov x1, x19
    bl tp_log_hex
    adr x0, msg_el0_farlog
    mov x1, x20
    bl tp_log_hex
    ldp x29, x30, [sp], #16
    adr x0, msg_el0_fault
    bl uart_puts
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x0, [x9, x10, lsl #3]
    bl uart_putdec
    adr x0, msg_el0_esr
    bl uart_puts
    ldr x0, [sp, #F_ESR]
    bl uart_puthex
    adr x0, msg_el0_far
    bl uart_puts
    mrs x0, far_el1
    bl uart_puthex
    adr x0, msg_el0_killed
    bl uart_puts

    // Let IRQs in before switching away: the hardware masked them on the
    // exception entry, and task_yield resumes the next EL1 task via `ret`
    // (not eret), so if we leave DAIF.I set the shell/wakeup task would run
    // with interrupts masked forever (UART/timer IRQs never fire -> hang).
    msr daifclr, #2

    // Kill the task and schedule away. task_yield saves this (dead) context;
    // the EXITED state guarantees it is never resumed.
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x0, [x9, x10, lsl #3]
    mov x1, #139                     // 128 + SIGSEGV(11): fault kill (#53)
    bl task_exit
    bl task_yield
    b .                              // unreachable: an EXITED task is not run

.size el0_sync_entry, . - el0_sync_entry


// ---- EL0 acceptance self-test (only built with -DEL0_SELFTEST) ----------
#ifdef EL0_SELFTEST
// el0_selftest_setup() — create one EL0 task, copy the embedded program into
// its slab, and leave it READY. start.S then enables IRQs and yields.
.global el0_selftest_setup
.type el0_selftest_setup, @function
el0_selftest_setup:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    movz x0, #0x40, lsl #32          // entry = USER_VA_BASE
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #8, lsl #12          // kernel stack (SP_EL1) for task 1 (32768)
    movz x2, #0x40, lsl #32          // user stack top = base + 0x1F0000
    movk x2, #0x1F, lsl #16
    bl task_create_user
    cmn x0, #1
    b.eq el0_setup_fail
    mov x19, x0                      // task id

    // slab PA = USER_PA_BASE + id * USER_SLAB_SIZE (identity mapped).
    movz x9, #0x5000, lsl #16
    lsl x10, x19, #21
    add x9, x9, x10

    adrp x10, user_program_start
    add x10, x10, :lo12:user_program_start
    adrp x11, user_program_end
    add x11, x11, :lo12:user_program_end
1:
    cmp x10, x11
    b.hs 2f
    ldrb w12, [x10], #1
    strb w12, [x9], #1
    b 1b
2:
    // Make the freshly written code visible to the instruction fetcher.
    dsb ish
    ic iallu
    dsb ish
    isb

    adr x0, msg_el0_start
    bl uart_puts
    mov x0, x19
    bl uart_putdec
    adr x0, msg_el0_start2
    bl uart_puts
    movz x0, #0x5000, lsl #16
    lsl x10, x19, #21
    add x0, x0, x10
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b el0_setup_done

el0_setup_fail:
    adr x0, msg_el0_nospace
    bl uart_puts

el0_setup_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size el0_selftest_setup, . - el0_selftest_setup
#endif

.section .rodata
msg_el0_pid: .asciz "EL0PID="
msg_el0_esrlog: .asciz "EL0ESR="
msg_el0_farlog: .asciz "EL0FAR="
msg_el0_fault:
    .asciz "EL0: killed task "
msg_el0_esr:
    .asciz " ESR=0x"
msg_el0_far:
    .asciz " FAR=0x"
msg_el0_killed:
    .asciz "\r\n"
msg_crlf:
    .asciz "\r\n"
#ifdef EL0_SELFTEST
msg_el0_start:
    .asciz "EL0: created user task "
msg_el0_start2:
    .asciz " slab=0x"
msg_el0_nospace:
    .asciz "EL0: FAIL (no task slot or user table)\r\n"
#endif
