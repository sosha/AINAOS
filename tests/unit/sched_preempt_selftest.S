// Dedicated EL0 timer-preemption acceptance image. A background user task
// spins without syscalls. A highest-priority user task sleeps until the timer
// makes it READY, exits immediately, and a kernel observer checks the result.

.equ PREEMPT_TCB_SIZE, 688
.equ PREEMPT_TCB_STATE, 140
.equ PREEMPT_TCB_WAKE, 152
.equ PREEMPT_TCB_EXSTAT, 684
.equ PREEMPT_ST_EXITED, 4
.equ PREEMPT_ST_SLEEPING, 5

.section .bss
.align 3
preempt_low_pid:  .zero 8
preempt_high_pid: .zero 8

.section .text
.align 4
.global sched_preempt_selftest_setup
.type sched_preempt_selftest_setup, @function
sched_preempt_selftest_setup:
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    // Background user task: a real EL0 CPU-bound loop.
    movz x0, #0x40, lsl #32
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #8, lsl #12
    movz x2, #0x40, lsl #32
    movk x2, #0x1F, lsl #16
    bl task_create_user
    cmp x0, #0
    b.lt preempt_setup_fail
    mov x19, x0
    adrp x9, preempt_low_pid
    add x9, x9, :lo12:preempt_low_pid
    str x19, [x9]
    mov x0, x19
    mov x1, #0
    bl task_set_priority
    cbnz x0, preempt_setup_fail
    mov x0, x19
    bl preempt_copy_user_blob

    // Highest-priority user task enters at the short exit routine in the blob.
    adrp x9, preempt_user_high
    add x9, x9, :lo12:preempt_user_high
    adrp x10, preempt_user_blob
    add x10, x10, :lo12:preempt_user_blob
    sub x9, x9, x10
    movz x0, #0x40, lsl #32
    add x0, x0, x9
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #16, lsl #12
    movz x2, #0x40, lsl #32
    movk x2, #0x1F, lsl #16
    bl task_create_user
    cmp x0, #0
    b.lt preempt_setup_fail
    mov x20, x0
    adrp x9, preempt_high_pid
    add x9, x9, :lo12:preempt_high_pid
    str x20, [x9]
    mov x0, x20
    mov x1, #3
    bl task_set_priority
    cbnz x0, preempt_setup_fail
    mov x0, x20
    bl preempt_copy_user_blob

    // Wake the high-priority task after the background task has started.
    adrp x9, g_tcb_array
    add x9, x9, :lo12:g_tcb_array
    mov x10, #PREEMPT_TCB_SIZE
    madd x21, x20, x10, x9
    mov w10, #PREEMPT_ST_SLEEPING
    str w10, [x21, #PREEMPT_TCB_STATE]
    bl timer_uptime_ns
    mov x10, #30
    mov x11, #1000
    mul x10, x10, x11
    mov x11, #1000
    mul x10, x10, x11
    add x0, x0, x10
    str x0, [x21, #PREEMPT_TCB_WAKE]

    // The normal observer wakes later, after the high-priority task exits.
    adr x0, sched_preempt_observer
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #24, lsl #12
    bl task_create
    cmp x0, #0
    b.lt preempt_setup_fail
    b preempt_setup_done

preempt_setup_fail:
    adr x0, preempt_setup_fail_msg
    bl uart_puts
preempt_setup_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size sched_preempt_selftest_setup, . - sched_preempt_selftest_setup

// x0=task id. Copy the PIC user blob into that task's 2 MiB physical slab.
.type preempt_copy_user_blob, @function
preempt_copy_user_blob:
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    movz x20, #0x5000, lsl #16
    lsl x21, x19, #21
    add x20, x20, x21
    adrp x21, preempt_user_blob
    add x21, x21, :lo12:preempt_user_blob
    adrp x22, preempt_user_blob_end
    add x22, x22, :lo12:preempt_user_blob_end
1:
    cmp x21, x22
    b.hs 2f
    ldrb w9, [x21], #1
    strb w9, [x20], #1
    b 1b
2:
    dsb ish
    ic iallu
    dsb ish
    isb
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ret
.size preempt_copy_user_blob, . - preempt_copy_user_blob

.global sched_preempt_observer
.type sched_preempt_observer, @function
sched_preempt_observer:
    mov x0, #60
    bl task_sleep

    adrp x9, preempt_high_pid
    add x9, x9, :lo12:preempt_high_pid
    ldr x19, [x9]
    adrp x9, g_tcb_array
    add x9, x9, :lo12:g_tcb_array
    mov x10, #PREEMPT_TCB_SIZE
    madd x9, x19, x10, x9
    ldr w10, [x9, #PREEMPT_TCB_STATE]
    cmp w10, #PREEMPT_ST_EXITED
    b.ne sched_preempt_fail
    ldr w10, [x9, #PREEMPT_TCB_EXSTAT]
    cmp w10, #42
    b.ne sched_preempt_fail

    adrp x9, preempt_low_pid
    add x9, x9, :lo12:preempt_low_pid
    ldr x0, [x9]
    bl tele_task_ticks
    cmp x0, #2
    b.lo sched_preempt_fail
    adr x0, preempt_pass_msg
    bl uart_puts
1:
    wfi
    b 1b

sched_preempt_fail:
    adr x0, preempt_fail_msg
    bl uart_puts
2:
    wfi
    b 2b
.size sched_preempt_observer, . - sched_preempt_observer

.section .text.user, "ax"
.align 4
.global preempt_user_blob
preempt_user_blob:
preempt_user_low:
    b preempt_user_low
    .align 4
.global preempt_user_high
preempt_user_high:
    mov x0, #42
    mov x8, #0                       // SYS_EXIT
    svc #0
    b .
.global preempt_user_blob_end
preempt_user_blob_end:

.section .rodata
preempt_pass_msg: .asciz "TIMER_PREEMPT_PASS\r\n"
preempt_fail_msg: .asciz "TIMER_PREEMPT_FAIL\r\n"
preempt_setup_fail_msg: .asciz "TIMER_PREEMPT_SETUP_FAIL\r\n"
