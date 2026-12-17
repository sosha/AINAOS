// kernel/sync.S — Kernel Synchronization Primitives (issue #171)
//
// Provides atomic operations, spinlocks, mutexes, and semaphores for
// thread-safe kernel data structures. Built on AArch64 Load-Acquire/
// Store-Release exclusive access primitives (LDAXR/STXR).
//
// Design goals:
// - Spinlocks: use LDAXR/STXR for test-and-test-with-yield style locking
// - Mutexes: single-waiter model with task-based blocking
// - Semaphores: counting semaphore with optional blocking
//
// NOTE: This implementation is designed to be preemptive-safe once issue
// #169 (Preemptive/Priority Scheduler) is implemented. For now, cooperation
// yields to other tasks, but the primitives are atomic and won't corrupt
// data even if interrupts are enabled.

// ============================================================================
// Atomic Operations Foundation
// ============================================================================

// ------------------------------------------------------------
// atomic_cmpxchg(ptr, old_val, new_val) -> actual value
// Compare-and-swap: if *ptr == old_val, set *ptr = new_val and return old_val.
// Otherwise returns the current value. Uses LDAXR/STXR for atomicity.
// Inputs:  x0 = ptr, x1 = old_val, x2 = new_val
// Output:  x0 = actual value (what was in *ptr)
// Clobbers: x3, x4
// ------------------------------------------------------------
.global atomic_cmpxchg
.type atomic_cmpxchg, @function
atomic_cmpxchg:
1:
    ldaxr x4, [x0]                 // load current value
    cmp x4, x1                      // x4 == old_val ?
    b.ne 2f                         // no: skip store
    stlxr w3, x2, [x0]              // try store new_val, w3 = success
    cbnz w3, 1b                     // failed: retry (monitor cleared, reload)
2:
    mov x0, x4                      // return actual value
    ret
.size atomic_cmpxchg, . - atomic_cmpxchg

// ------------------------------------------------------------
// atomic_fetch_add(ptr, val) -> previous value
// Atomic fetch-and-add: *ptr += val, return old value.
// Inputs:  x0 = ptr, x1 = value to add
// Output:  x0 = old value before the add
// ------------------------------------------------------------
.global atomic_fetch_add
.type atomic_fetch_add, @function
atomic_fetch_add:
1:
    ldaxr x2, [x0]                  // load current
    add x3, x2, x1                  // new = current + val
    stlxr w4, x3, [x0]              // try store, w4 = success
    cbnz w4, 1b                     // failed: retry
    mov x0, x2                      // return old value
    ret

// ------------------------------------------------------------
// atomic_load(ptr) -> value
// Atomic load with acquire semantics (prevents reordering before load).
// ------------------------------------------------------------
.global atomic_load
.type atomic_load, @function
atomic_load:
    ldar x0, [x0]
    ret

// ------------------------------------------------------------
// atomic_store(ptr, val)
// Atomic store with release semantics (prevents reordering after store).
// ------------------------------------------------------------
.global atomic_store
.type atomic_store, @function
atomic_store:
    stlr x1, [x0]
    ret

// ============================================================================
// Spinlocks
// ============================================================================

.equ SPINLOCK_UNLOCKED, 0
.equ SPINLOCK_LOCKED,   1

// --------------------------------------------------------------------------
// Basic spinlock: spin_lock() / spin_unlock()
// Uses a simple spin-wait loop with yield hints. For very short critical
// sections, this is more efficient than sleeping+waking.
// --------------------------------------------------------------------------

.global spin_lock
.type spin_lock, @function
spin_lock:
    // x0 = pointer to lock word (i32 in .bss, aligned)
    mov w1, #SPINLOCK_LOCKED
1:
    ldaxr w2, [x0]                  // load lock word
    cbnz w2, 1b                       // if locked, spin
    stlxr w3, w1, [x0]                // try to store LOCKED
    cbnz w3, 1b                       // if store failed, retry
    ret

.global spin_unlock
.type spin_unlock, @function
spin_unlock:
    // Release with STLR (store-literal, release semantics)
    stlr wzr, [x0]
    ret

// --------------------------------------------------------------------------
// Interrupt-safe spinlock: spin_lock_irq() / spin_unlock_irq()
// Saves and restores the DAIF mask to prevent deadlock.
// Stored in a hidden variable to avoid stack juggling.
// --------------------------------------------------------------------------

.section .bss
.align 4
.global g_irq_state_save
g_irq_state_save:
    .zero 8

.section .text
.align 4

.global spin_lock_irq
.type spin_lock_irq, @function
spin_lock_irq:
    mrs x1, daif                        // save current DAIF
    orr x2, x1, #0x80                  // set I bit (bit 7) to mask IRQs
    msr daif, x2                       // disable IRQs
    mov x2, #SPINLOCK_LOCKED
1:
    ldaxr w3, [x0]
    cbnz w3, 1b
    stlxr w4, w2, [x0]
    cbnz w4, 1b
    // Save IRQ state to global
    adrp x5, g_irq_state_save
    add x5, x5, :lo12:g_irq_state_save
    str w1, [x5]
    ret

.global spin_unlock_irq
.type spin_unlock_irq, @function
spin_unlock_irq:
    stlr wzr, [x0]                    // release lock
    adrp x1, g_irq_state_save
    add x1, x1, :lo12:g_irq_state_save
    ldr w1, [x1]
    msr daif, x1                       // restore IRQ state
    ret

// ============================================================================
// Mutex
// ============================================================================

.equ MUTEX_UNLOCKED,  0
.equ MUTEX_LOCKED,    1

.section .text
.align 4

.global mutex_init
.type mutex_init, @function
mutex_init:
    // x0 = mutex pointer
    str wzr, [x0]                    // initialize to UNLOCKED
    ret

.global mutex_lock
.type mutex_lock, @function
mutex_lock:
    // x0 = mutex pointer. Adaptive: spin briefly, then (if the scheduler is
    // live and IRQs are enabled) task_sleep(1) to let the holder make
    // progress. Pre-scheduler / IRQ-masked callers busy-spin instead of
    // parking (same guard as task_sleep, issue #165).
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // mutex ptr

    mrs x10, daif
    tbnz x10, #7, mutex_lock_spin    // I bit set => sleeping can't wake
    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr x9, [x9]
    cbz x9, mutex_lock_spin          // scheduler not live => spin only

    // Scheduler is live: short adaptive spin, then sleep.
    mov x20, #1000
1:
    ldar w3, [x19]                   // acquire load of lock word
    cbz w3, 4f                       // looks unlocked: try the CAS
    subs x20, x20, #1
    b.ne 1b
    mov x0, #1
    bl task_sleep                    // let the holder run; task_sleep clobbers x0-x18
    mov x0, x19                      // restore mutex ptr after task_sleep
    b 1b
4:
    mov x0, x19
    mov x1, #MUTEX_UNLOCKED          // expected old value
    mov x2, #MUTEX_LOCKED            // new value
    bl atomic_cmpxchg                // x0 = actual old value
    cmp x0, #MUTEX_UNLOCKED
    b.eq 3f                          // got the lock
    b 1b                             // raced: spin again
3:
    mov x0, x19                       // convention: return the mutex pointer
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

mutex_lock_spin:
    // Pre-scheduler / IRQ-masked fallback: busy-poll the CAS. On a single
    // holder this terminates once the owner releases.
    mov x0, x19
    mov x1, #MUTEX_UNLOCKED
    mov x2, #MUTEX_LOCKED
1:
    bl atomic_cmpxchg
    cmp x0, #MUTEX_UNLOCKED
    b.eq 3b
    yield
    b 1b

.global mutex_unlock
.type mutex_unlock, @function
mutex_unlock:
    // Release with release semantics; a waiter polling task_sleep(1) or
    // spinning will observe the clear on its next attempt.
    stlr wzr, [x0]
    ret

// ============================================================================
// Semaphore
// ============================================================================

.equ SEMAPHORE_EMPTY, 0

// Semaphore structure: [0] = count (8 bytes), [8] = wait queue (placeholder)

.global sem_init
.type sem_init, @function
sem_init:
    // x0 = semaphore pointer, x1 = initial count
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    str x20, [x19]                       // store initial count
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    mov x0, #0                         // return 0 (success)
    ret

.global sem_wait
.type sem_wait, @function
sem_wait:
    // x0 = semaphore pointer. Decrement count atomically; if it would go
    // negative, block (scheduler live) or busy-spin (pre-scheduler / IRQs
    // masked) — mirrors the task_sleep guard from issue #165.
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // semaphore ptr

    // Scheduler live and IRQs unmasked? Otherwise blocking never wakes.
    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr x9, [x9]
    cbz x9, sem_wait_spin
    mrs x10, daif
    tbnz x10, #7, sem_wait_spin

    // Scheduler path: CAS the count; if it's 0, sleep and retry.
    mov x0, x19
1:
    ldaxr x2, [x0]                   // load current count
    cbz x2, 2f                       // count == 0: would block
    sub x3, x2, #1
    stlxr w4, x3, [x0]               // try store count-1
    cbnz w4, 1b                      // failed: retry
    b sem_wait_done                  // success
2:
    mov x0, #1
    bl task_sleep                    // wait for a sem_post to bump the count
    mov x0, x19                      // restore sem ptr
    b 1b

sem_wait_spin:
    // Pre-scheduler / IRQ-masked fallback: busy-poll until count > 0,
    // then CAS it down. Never parks, mirrors task_sleep fallback.
    // Must use ldaxr/stlxr pair so the exclusive monitor is set.
    mov x0, x19
1:
    ldaxr x2, [x0]                  // load with exclusive monitor
    cbz x2, 1b                      // count == 0: keep polling
    // count > 0: try to decrement via CAS (expected=count, new=count-1)
    mov x1, x2
    sub x3, x2, #1
    stlxr w4, x3, [x0]              // try store count-1
    cbnz w4, 1b                     // failed: retry with fresh load
    b sem_wait_done                 // success

sem_wait_done:
    mov x0, #0                       // return success
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.global sem_post
.type sem_post, @function
sem_post:
    // x0 = semaphore pointer. Bump the count atomically; any waiter
    // sleeping in task_sleep(1) or polling observes it on retry.
    stp x29, x30, [sp, #-16]!
    mov x29, sp
1:
    ldaxr x2, [x0]                   // load count
    add x3, x2, #1                   // new = current + 1
    stlxr w4, x3, [x0]               // try store
    cbnz w4, 1b                      // failed: retry
    dsb ish                          // memory barrier
    sev                              // wake any WFE spinners on other CPUs
    mov x0, #0                       // return success
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Reader-Writer Lock (bonus: useful for MMU, FS, framebuffer)
// ============================================================================

.equ RWLOCK_READERBITS, -4            // negative = readers -1
.equ RWLOCK_WRITELOCKED, 0            // 0 = write-locked, no readers

.section .bss
.align 4
.global g_rwlock_waiters
g_rwlock_waiters:
    .zero 8

.section .text
.align 4

.global rwlock_read_lock
.type rwlock_read_lock, @function
rwlock_read_lock:
    // Try to increment reader count while write-locked == 0
    mov x1, #1
1:
    ldaxr x2, [x0]
    cmp x2, #0
    b.lt 1b                              // if write-locked, spin wait
    add x3, x2, x1                       // increment reader count
    stlxr w4, x3, [x0]
    cbnz w4, 1b
    ret

.global rwlock_read_unlock
.type rwlock_read_unlock, @function
rwlock_read_unlock:
    mov x1, #-1
    ldaxr x2, [x0]
1:
    add x3, x2, x1
    stlxr w4, x3, [x0]
    cbnz w4, 1b
    ret

.global rwlock_write_lock
.type rwlock_write_lock, @function
rwlock_write_lock:
    mov w1, #RWLOCK_WRITELOCKED
1:
    ldaxr w2, [x0]
    cbz w2, 2f                         // if 0, try to lock for write
    wfe                                  // wait for change
    b 1b
2:
    stlxr w3, w1, [x0]
    cbnz w3, 1b
    ret

.global rwlock_write_unlock
.type rwlock_write_unlock, @function
rwlock_write_unlock:
    str wzr, [x0]
    dsb ish
    sev
    ret