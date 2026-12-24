// QEMU fixture for the synchronization primitives and semaphore wake path.

.equ SYNC_TCB_SIZE, 688
.equ SYNC_TCB_STATE, 140
.equ SYNC_ST_SLEEPING, 5

.section .bss
.align 3
sync_test_sem:
    .zero 8
sync_test_counter:
    .zero 8
sync_test_stage:
    .zero 8
sync_test_primitives_ok:
    .zero 8
sync_test_waiter_blocked:
    .zero 8
sync_test_spinlock:
    .zero 8
sync_test_mutex:
    .zero 8

.section .text
.align 4

.global sync_selftest_setup
.type sync_selftest_setup, @function
sync_selftest_setup:
    stp x29, x30, [sp, #-16]!
    adrp x9, sync_test_counter
    add x9, x9, :lo12:sync_test_counter
    mov x10, #41
    mov x0, x9
    mov x1, x10
    bl atomic_store

    adrp x0, sync_test_counter
    add x0, x0, :lo12:sync_test_counter
    bl atomic_load
    cmp x0, #41
    b.ne 1f

    adrp x0, sync_test_counter
    add x0, x0, :lo12:sync_test_counter
    mov x1, #41
    mov x2, #42
    bl atomic_cmpxchg
    cmp x0, #41
    b.ne 1f

    adrp x0, sync_test_counter
    add x0, x0, :lo12:sync_test_counter
    mov x1, #1
    bl atomic_fetch_add
    cmp x0, #42
    b.ne 1f
    adrp x9, sync_test_counter
    add x9, x9, :lo12:sync_test_counter
    ldr x10, [x9]
    cmp x10, #43
    b.ne 1f

    adrp x0, sync_test_spinlock
    add x0, x0, :lo12:sync_test_spinlock
    bl spinlock_init
    adrp x0, sync_test_spinlock
    add x0, x0, :lo12:sync_test_spinlock
    bl spin_lock
    adrp x0, sync_test_spinlock
    add x0, x0, :lo12:sync_test_spinlock
    bl spin_unlock

    adrp x0, sync_test_mutex
    add x0, x0, :lo12:sync_test_mutex
    bl mutex_init
    adrp x0, sync_test_mutex
    add x0, x0, :lo12:sync_test_mutex
    bl mutex_lock
    adrp x0, sync_test_mutex
    add x0, x0, :lo12:sync_test_mutex
    bl mutex_unlock

    adrp x9, sync_test_primitives_ok
    add x9, x9, :lo12:sync_test_primitives_ok
    mov x10, #1
    str x10, [x9]
    b 2f
1:
    adrp x9, sync_test_primitives_ok
    add x9, x9, :lo12:sync_test_primitives_ok
    str xzr, [x9]
2:
    adrp x0, sync_test_sem
    add x0, x0, :lo12:sync_test_sem
    mov x1, #0
    bl sem_init

    adr x0, sync_waiter_entry
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #8, lsl #12
    bl task_create

    adr x0, sync_poster_entry
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #16, lsl #12
    bl task_create
    ldp x29, x30, [sp], #16
    ret

.global sync_waiter_entry
.type sync_waiter_entry, @function
sync_waiter_entry:
    adrp x9, sync_test_stage
    add x9, x9, :lo12:sync_test_stage
    mov x10, #1
    str x10, [x9]

    adrp x0, sync_test_sem
    add x0, x0, :lo12:sync_test_sem
    bl sem_wait
    cbnz x0, sync_test_fail

    adrp x9, sync_test_stage
    add x9, x9, :lo12:sync_test_stage
    ldr x10, [x9]
    cmp x10, #2
    b.ne sync_test_fail
    adrp x9, sync_test_waiter_blocked
    add x9, x9, :lo12:sync_test_waiter_blocked
    ldr x10, [x9]
    cmp x10, #1
    b.ne sync_test_fail
    adrp x9, sync_test_primitives_ok
    add x9, x9, :lo12:sync_test_primitives_ok
    ldr x10, [x9]
    cmp x10, #1
    b.ne sync_test_fail

    adr x0, sync_sem_wake_msg
    bl uart_puts
    adr x0, sync_pass_msg
    bl uart_puts
    mov x0, #1
    mov x1, #0
    bl task_exit
1:
    bl task_yield
    b 1b

.global sync_poster_entry
.type sync_poster_entry, @function
sync_poster_entry:
    adrp x9, sync_test_stage
    add x9, x9, :lo12:sync_test_stage
    ldr x10, [x9]
    cmp x10, #1
    b.ne sync_test_fail

    adrp x9, g_tcb_array
    add x9, x9, :lo12:g_tcb_array
    add x9, x9, #SYNC_TCB_SIZE
    ldr w10, [x9, #SYNC_TCB_STATE]
    cmp w10, #SYNC_ST_SLEEPING
    b.ne sync_test_fail
    adrp x9, sync_test_waiter_blocked
    add x9, x9, :lo12:sync_test_waiter_blocked
    mov x10, #1
    str x10, [x9]

    adrp x9, sync_test_stage
    add x9, x9, :lo12:sync_test_stage
    mov x10, #2
    str x10, [x9]

    adrp x0, sync_test_sem
    add x0, x0, :lo12:sync_test_sem
    bl sem_post
    cbnz x0, sync_test_fail
    mov x0, #2
    mov x1, #0
    bl task_exit
2:
    bl task_yield
    b 2b

sync_test_fail:
    adr x0, sync_fail_msg
    bl uart_puts
1:
    bl task_yield
    b 1b

.section .rodata
sync_sem_wake_msg:
    .asciz "SYNC_SEM_WAKE: waiter resumed after post\r\n"
sync_pass_msg:
    .asciz "SYNC_PASS\r\n"
sync_fail_msg:
    .asciz "SYNC_FAIL\r\n"
