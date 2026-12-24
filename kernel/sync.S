// kernel/sync.S — AArch64 atomic and synchronization primitives.

.section .text
.align 4

.global atomic_cmpxchg
.type atomic_cmpxchg, @function
// atomic_cmpxchg(x0=address, x1=expected, x2=replacement) -> observed value
atomic_cmpxchg:
1:
    ldaxr x4, [x0]
    cmp x4, x1
    b.ne 2f
    stlxr w3, x2, [x0]
    cbnz w3, 1b
    mov x0, x4
    ret
2:
    clrex
    mov x0, x4
    ret

.global atomic_load
.type atomic_load, @function
atomic_load:
    ldar x0, [x0]
    ret

.global atomic_store
.type atomic_store, @function
atomic_store:
    stlr x1, [x0]
    ret

.global atomic_fetch_add
.type atomic_fetch_add, @function
// atomic_fetch_add(x0=address, x1=increment) -> x0=previous value
atomic_fetch_add:
1:
    ldaxr x2, [x0]
    add x3, x2, x1
    stlxr w4, x3, [x0]
    cbnz w4, 1b
    mov x0, x2
    ret

.global spin_lock
.type spin_lock, @function
spin_lock:
1:
    ldaxr w1, [x0]
    cbnz w1, 1b
    mov w1, #1
    stlxr w2, w1, [x0]
    cbnz w2, 1b
    ret

.global spin_unlock
.type spin_unlock, @function
spin_unlock:
    stlr wzr, [x0]
    ret

.global spinlock_init
.type spinlock_init, @function
spinlock_init:
    str wzr, [x0]
    ret

.global spinlock_lock
.type spinlock_lock, @function
spinlock_lock:
    b spin_lock

.global spinlock_unlock
.type spinlock_unlock, @function
spinlock_unlock:
    b spin_unlock

.global mutex_init
.type mutex_init, @function
mutex_init:
    str wzr, [x0]
    ret

.global mutex_lock
.type mutex_lock, @function
mutex_lock:
    stp x19, x20, [sp, #-16]!
    stp x29, x30, [sp, #-16]!
    mov x19, x0
    mrs x10, daif
    tbnz x10, #7, mutex_lock_spin
    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr x9, [x9]
    cbz x9, mutex_lock_spin
    mov x20, #1000
1:
    ldar w3, [x19]
    cbz w3, 2f
    subs x20, x20, #1
    b.ne 1b
    mov x0, #1
    bl task_sleep
    mov x20, #1000
    b 1b
2:
    mov x0, x19
    mov x1, #0
    mov x2, #1
    bl atomic_cmpxchg
    cbz x0, mutex_lock_done
    mov x20, #1000
    b 1b
mutex_lock_spin:
    mov x0, x19
1:
    mov x1, #0
    mov x2, #1
    bl atomic_cmpxchg
    cbz x0, mutex_lock_done
    yield
    b 1b
mutex_lock_done:
    mov x0, x19
    ldp x29, x30, [sp], #16
    ldp x19, x20, [sp], #16
    ret

.global mutex_unlock
.type mutex_unlock, @function
mutex_unlock:
    stlr wzr, [x0]
    ret

.global sem_init
.type sem_init, @function
// sem_init(x0=address, x1=initial count) -> 0
sem_init:
    stlr x1, [x0]
    mov x0, #0
    ret

.global sem_wait
.type sem_wait, @function
// sem_wait(x0=address) -> 0; cooperatively yields while the count is zero.
sem_wait:
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr x9, [x9]
    cbz x9, sem_wait_spin
    mrs x10, daif
    tbnz x10, #7, sem_wait_spin
1:
    ldaxr x1, [x19]
    cbz x1, 2f
    sub x2, x1, #1
    stlxr w3, x2, [x19]
    cbnz w3, 1b
    mov x0, #0
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
2:
    clrex
    mov x0, #1
    bl task_sleep
    b 1b
sem_wait_spin:
    ldaxr x1, [x19]
    cbz x1, sem_wait_spin
    sub x2, x1, #1
    stlxr w3, x2, [x19]
    cbnz w3, sem_wait_spin
    mov x0, #0
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.global sem_post
.type sem_post, @function
// sem_post(x0=address) -> 0, or -1 if the count is already UINT64_MAX.
sem_post:
1:
    ldaxr x1, [x0]
    cmn x1, #1
    b.eq 2f
    add x2, x1, #1
    stlxr w3, x2, [x0]
    cbnz w3, 1b
    mov x0, #0
    ret
2:
    clrex
    mov x0, #-1
    ret
