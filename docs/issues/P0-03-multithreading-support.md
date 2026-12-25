# Issue: Multithreading Support

**Title:** Add kernel threads / lightweight threading model
**Priority:** P0 (Critical — LLM inference parallelism, concurrent device drivers)
**Labels:** `threads`, `scheduler`, `performance`, `p0`
**Target Device:** BLU Pure XL (MT6795, octa-core Cortex-A53), then production device
**Status:** In progress — one-to-one user threads are implemented; LLM inference is not yet split across threads.

## Problem

AINAOS schedules tasks, not threads. There is no concept of multiple threads of execution within a single address space or task. The research documents cover many-to-one, one-to-one, and many-to-many threading models — none are implemented.

For a personal intelligence device:
- LLM inference benefits from thread-level parallelism across the 8 A53 cores (matrix multiply, attention)
- Device drivers (touch, sensors, radio) need kernel threads for async event handling
- The GUI compositing thread should be separate from the input thread
- Blocking I/O (eMMC read of model weights) should not block the whole task

## Why This Matters for AINAOS

A personal assistant must do multiple things at once: listen for input, run inference, render UI, and manage device state. Without threads, each of these requires a separate heavy task with separate address space overhead. Threads share memory and are lighter weight — essential on a 3 GB device.

## Acceptance Criteria

- [x] `thread_create(entry, stack, arg)` — create a thread within an existing task
- [x] Threads share the parent task's address space (TTBR0), file descriptor table, and IPC mailbox
- [x] Each thread has its own stack, PC, SP, callee-saved registers, and NEON state
- [x] `thread_yield()`, `thread_exit()`, `thread_join()` library calls
- [x] Scheduler schedules threads as independent TCBs in the shared process group
- [x] Mutex-protected shared data between threads (user atomic mutex; see P0-04 for kernel mutexes)
- [x] Unit test: two threads in one task increment a shared counter under QEMU
- [x] LLM inference runs independent Q/K/V projections across the caller and two sibling threads for dimensions >=128

QEMU parity is verified for dimensions 32, 128, and 256. MT6795 throughput
measurement with secondary CPUs online remains outstanding; see
`docs/hardware/threads.md`.

See `docs/hardware/threads.md` for the ABI, shared-state model, test, and remaining limits.

## Related Research

- `reference/os-design-research/Multithreading in OS - Different Models - GeeksforGeeks.html`
- `reference/os-design-research/Process Synchronization in Operating System - GeeksforGeeks.html`

## Dependencies

- Depends on: P0-02 preemptive scheduler (threads need preemption to be useful)
- Depends on: P0-04 synchronization primitives (threads share memory, need locks)
- Blocks: LLM performance, concurrent device drivers, responsive UI

## Notes for Implementation

- One-to-one model (1 kernel thread per user thread) is simplest for assembly implementation
- Thread control block (TCB extension): +16 bytes per thread for stack pointer and thread-local storage
- Keep it embedded-simple: no thread priorities beyond task priority, no thread groups
