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

// IRQ-save spinlock. x0 is a 32-bit lock word. Return the caller's DAIF in
// x1; preserve it across the critical section and pass it back to unlock.
// This keeps save state per caller, so concurrent CPUs do not share a slot.
.global spin_lock_irq
.type spin_lock_irq, @function
spin_lock_irq:
    mrs x1, daif
    orr x2, x1, #0x80
    msr daif, x2
    mov w2, #1
1:
    ldaxr w3, [x0]
    cbnz w3, 1b
    stlxr w4, w2, [x0]
    cbnz w4, 1b
    ret

.global spin_unlock_irq
.type spin_unlock_irq, @function
spin_unlock_irq:
    stlr wzr, [x0]
    msr daif, x1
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

// Mutex values hold owner task ID + 1 (zero remains unlocked). A bounded
// side table records each held mutex and its strongest waiter donation.
// Configuration priorities live separately in g_task_base_prio.
.section .bss
.align 6
.global g_mutex_pi_guard
g_mutex_pi_guard:
    .zero 4
.align 3
g_mutex_pi_locks:
    .zero 24 * 32                    // address, owner+1, highest waiter prio
.section .text
.align 4

// Recompute a task's effective priority while g_mutex_pi_guard is held.
// x0 = task id. Clobbers x9-x14.
.type mutex_pi_recompute_locked, @function
mutex_pi_recompute_locked:
    mov x12, x0
    adrp x9, g_task_base_prio
    add x9, x9, :lo12:g_task_base_prio
    ldr x13, [x9, x12, lsl #3]
    mov x14, x13
    adrp x9, g_mutex_pi_locks
    add x9, x9, :lo12:g_mutex_pi_locks
    mov x10, #32
1:
    ldr x11, [x9]
    cbz x11, 2f
    ldr x11, [x9, #8]
    sub x11, x11, #1
    cmp x11, x12
    b.ne 2f
    ldr x11, [x9, #16]
    cmp x11, x14
    csel x14, x11, x14, hi
2:
    add x9, x9, #24
    subs x10, x10, #1
    b.ne 1b
    mov x0, x12
    mov x1, x14
    b tele_task_set_prio

// mutex_pi_recompute_task(x0 = task id): reapply donations after changing
// the configured/base priority.
.global mutex_pi_recompute_task
.type mutex_pi_recompute_task, @function
mutex_pi_recompute_task:
    stp x19, x20, [sp, #-16]!
    stp x29, x30, [sp, #-16]!
    mov x19, x0
    adrp x0, g_mutex_pi_guard
    add x0, x0, :lo12:g_mutex_pi_guard
    bl spin_lock_irq
    mov x20, x1
    mov x0, x19
    bl mutex_pi_recompute_locked
    adrp x0, g_mutex_pi_guard
    add x0, x0, :lo12:g_mutex_pi_guard
    mov x1, x20
    bl spin_unlock_irq
    ldp x29, x30, [sp], #16
    ldp x19, x20, [sp], #16
    ret
.size mutex_pi_recompute_task, . - mutex_pi_recompute_task

// mutex_pi_try_acquire(x0=mutex, x1=owner+1) -> 0 if acquired, else owner+1.
.type mutex_pi_try_acquire, @function
mutex_pi_try_acquire:
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x29, x30, [sp, #-16]!
    mov x21, x0
    mov x22, x1
    adrp x0, g_mutex_pi_guard
    add x0, x0, :lo12:g_mutex_pi_guard
    bl spin_lock_irq
    mov x20, x1
    ldar x9, [x21]
    cbnz x9, 2f
    stlr x22, [x21]
    adrp x10, g_mutex_pi_locks
    add x10, x10, :lo12:g_mutex_pi_locks
    mov x11, #32
1:
    ldr x12, [x10]
    cbz x12, 3f
    add x10, x10, #24
    subs x11, x11, #1
    b.ne 1b
    b 4f                               // table full: mutex still works sans PI
3:
    str x21, [x10]
    str x22, [x10, #8]
    str xzr, [x10, #16]
4:
    mov x9, xzr
    b 5f
2:
    mov x9, x9
5:
    adrp x0, g_mutex_pi_guard
    add x0, x0, :lo12:g_mutex_pi_guard
    mov x1, x20
    bl spin_unlock_irq
    mov x0, x9
    ldp x29, x30, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ret
.size mutex_pi_try_acquire, . - mutex_pi_try_acquire

// mutex_pi_donate(x0=mutex address, x1=waiter effective priority).
.type mutex_pi_donate, @function
.global mutex_pi_donate
mutex_pi_donate:
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x29, x30, [sp, #-16]!
    mov x21, x0
    mov x22, x1
    adrp x0, g_mutex_pi_guard
    add x0, x0, :lo12:g_mutex_pi_guard
    bl spin_lock_irq
    mov x20, x1
    ldar x23, [x21]
    cbz x23, 3f
    adrp x9, g_mutex_pi_locks
    add x9, x9, :lo12:g_mutex_pi_locks
    mov x10, #32
1:
    ldr x11, [x9]
    cmp x11, x21
    b.ne 2f
    ldr x11, [x9, #8]
    cmp x11, x23
    b.ne 2f
    ldr x11, [x9, #16]
    cmp x22, x11
    csel x11, x22, x11, hi
    str x11, [x9, #16]
    sub x0, x23, #1
    bl mutex_pi_recompute_locked
    b 3f
2:
    add x9, x9, #24
    subs x10, x10, #1
    b.ne 1b
3:
    adrp x0, g_mutex_pi_guard
    add x0, x0, :lo12:g_mutex_pi_guard
    mov x1, x20
    bl spin_unlock_irq
    ldp x29, x30, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ret
.size mutex_pi_donate, . - mutex_pi_donate

// mutex_pi_release(x0=mutex address, x1=owner+1). Clear ownership and
// recompute the old owner's priority from its base and remaining locks.
.type mutex_pi_release, @function
mutex_pi_release:
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x29, x30, [sp, #-16]!
    mov x21, x0
    mov x22, x1
    adrp x0, g_mutex_pi_guard
    add x0, x0, :lo12:g_mutex_pi_guard
    bl spin_lock_irq
    mov x20, x1
    ldar x9, [x21]
    cmp x9, x22
    b.ne 3f
    stlr xzr, [x21]
    adrp x9, g_mutex_pi_locks
    add x9, x9, :lo12:g_mutex_pi_locks
    mov x10, #32
1:
    ldr x11, [x9]
    cmp x11, x21
    b.ne 2f
    ldr x11, [x9, #8]
    cmp x11, x22
    b.ne 2f
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    sub x0, x22, #1
    bl mutex_pi_recompute_locked
    b 3f
2:
    add x9, x9, #24
    subs x10, x10, #1
    b.ne 1b
3:
    adrp x0, g_mutex_pi_guard
    add x0, x0, :lo12:g_mutex_pi_guard
    mov x1, x20
    bl spin_unlock_irq
    ldp x29, x30, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ret
.size mutex_pi_release, . - mutex_pi_release

.global mutex_lock
.type mutex_lock, @function
mutex_lock:
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x29, x30, [sp, #-16]!
    mov x19, x0
    bl sched_current_task
    add x20, x0, #1
    mrs x10, daif
    tbnz x10, #7, mutex_lock_spin
    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr x9, [x9]
    cbz x9, mutex_lock_spin
    mov x21, #1000
1:
    mov x0, x19
    mov x1, x20
    bl mutex_pi_try_acquire
    cbz x0, mutex_lock_done
    bl sched_current_task
    bl tele_task_prio
    mov x1, x0
    mov x0, x19
    bl mutex_pi_donate
    subs x21, x21, #1
    cbnz x21, 1b
    bl sched_current_task
    add x20, x0, #1
    mov x21, #1000
    mov x0, #1
    bl task_sleep
    b 1b
mutex_lock_spin:
1:
    mov x0, x19
    mov x1, x20
    bl mutex_pi_try_acquire
    cbz x0, mutex_lock_done
    yield
    b 1b
mutex_lock_done:
    mov x0, x19
    ldp x29, x30, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ret

.global mutex_unlock
.type mutex_unlock, @function
mutex_unlock:
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    bl sched_current_task
    add x1, x0, #1
    mov x0, x19
    bl mutex_pi_release
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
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

// Reader-writer lock word: -1 means a writer owns it; nonnegative values
// count readers. All operations use a naturally aligned 64-bit word.
.equ RWLOCK_WRITER, -1

.global rwlock_read_lock
.type rwlock_read_lock, @function
rwlock_read_lock:
    mov x1, #1
1:
    ldaxr x2, [x0]
    cmp x2, #0
    b.lt 1b
    add x3, x2, x1
    stlxr w4, x3, [x0]
    cbnz w4, 1b
    ret

.global rwlock_read_unlock
.type rwlock_read_unlock, @function
rwlock_read_unlock:
    mov x1, #-1
1:
    ldaxr x2, [x0]
    add x3, x2, x1
    stlxr w4, x3, [x0]
    cbnz w4, 1b
    ret

.global rwlock_write_lock
.type rwlock_write_lock, @function
rwlock_write_lock:
    mov x1, #RWLOCK_WRITER
1:
    ldaxr x2, [x0]
    cbnz x2, 1b
    stlxr w3, x1, [x0]
    cbnz w3, 1b
    ret

.global rwlock_write_unlock
.type rwlock_write_unlock, @function
rwlock_write_unlock:
    stlr xzr, [x0]
    ret
