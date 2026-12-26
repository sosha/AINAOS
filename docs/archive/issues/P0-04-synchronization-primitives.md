# Issue: Kernel Synchronization Primitives (Mutexes, Semaphores, Spinlocks)

**Title:** Implement mutexes, semaphores, and spinlocks for kernel and driver synchronization  
**Priority:** P0 (Critical — preemption + threads require safe shared data access)  
**Labels:** `sync`, `kernel`, `drivers`, `p0`  
**Target Device:** BLU Pure XL (MT6795), then production device  
**Status:** Open  

## Problem

AINAOS has no synchronization primitives. The research documents cover critical sections, semaphores, mutexes, condition variables, and deadlock handling — none are implemented. Currently the only "synchronization" is disabling IRQs (`daifset`) or cooperative yielding, which is insufficient once preemption and threads exist.

Shared kernel data that needs protection:
- Scheduler run queues and TCB array
- IPC mailboxes (`kernel/syscall.S`)
- Framebuffer and backbuffer (`gui/` and `platform/mt6795/fb_lk_reuse.S`)
- expdb ring buffer (`kernel/expdb.S`)
- AINA-FS metadata (inode table, block bitmap)
- Device driver registers (UART, MMC, I2C, DISP)

## Why This Matters for AINAOS

Once the scheduler preempts tasks and threads run concurrently, unsynchronized access to shared data will cause corruption. A personal assistant running LLM inference while handling touch input and rendering UI cannot have data races in the framebuffer or IPC mailboxes.

## Acceptance Criteria

- [ ] Spinlock: `spin_lock()` / `spin_unlock()` using `LDREX`/`STREX` or `CAS` (AArch64 atomic)
  - Interrupt-safe variant: saves/disables IRQs, restores on unlock
- [ ] Mutex: `mutex_lock()` / `mutex_unlock()` with blocking (task sleeps, scheduler picks another)
- [ ] Semaphore: `sem_init()`, `sem_wait()`, `sem_post()` with count
- [ ] All primitives in `kernel/sync.S` or `kernel/mutex.S`
- [ ] Deadlock detection optional (simple lock-ordering documentation is acceptable for embedded)
- [ ] Protect at minimum: scheduler run queues, IPC mailboxes, expdb ring, AINA-FS metadata
- [ ] Unit test: two threads increment shared counter under mutex, verify no corruption

## Related Research

- `reference/os-design-research/Process Synchronization in Operating System - GeeksforGeeks.html`
- `reference/os-design-research/Solutions to Process Synchronization Problems - GeeksforGeeks.html`
- `reference/os-design-research/Deadlock in Operating System - GeeksforGeeks.html`
- `reference/os-design-research/Handling Deadlocks - GeeksforGeeks.html`

## Dependencies

- Depends on: P0-02 preemptive scheduler
- Depends on: P0-03 multithreading
- Blocks: all concurrent kernel/driver code, LLM + UI coexistence

## Notes for Implementation

- Spinlocks for very short critical sections (register access, scheduler queue manipulation)
- Mutexes for longer sections (FS operations, expdb writes, device init)
- No condition variables initially — use semaphore-based wait/wake
- Document lock ordering to prevent deadlock (embedded, no dynamic lock detection)
