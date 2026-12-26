# Issue: Multicore Load Balancing (Octa-core A53)

**Title:** Enable symmetric multiprocessing with load balancing across 8 cores  
**Priority:** P1 (Important — production performance, LLM parallelism)  
**Labels:** `smp`, `multicore`, `performance`, `p1`  
**Target Device:** BLU Pure XL (MT6795, octa-core Cortex-A53), production device  
**Status:** Open  

## Problem

AINAOS starts single-core. `smp.S` exists and `SMP_BRINGUP` can start secondaries via PSCI CPU_ON, but the scheduler stays single-core (`#25` note: "the scheduler stays single-core"). There are no per-core run queues, no load balancing, and no CPU affinity.

## Why This Matters for AINAOS

The BLU Pure XL has 8 Cortex-A53 cores at 2.0 GHz. LLM inference, audio processing, GUI compositing, and device drivers can all run in parallel. Using only one core wastes 87% of compute capacity — unacceptable for "great performance."

## Acceptance Criteria

- [x] Per-core run queues (or global queue with locking)
- [x] Load balancing: move tasks from overloaded to idle cores
- [x] CPU affinity hints: LLM daemon pinned to specific core(s), GUI on another
- [x] Inter-processor interrupts (IPI) for cross-core rescheduling
- [x] Secondary cores parked in `wfi` when idle
- [x] Unit test: 4 CPU-bound tasks distributed across 4 cores, verify all run concurrently

## Implementation Notes

- `kernel/sched/sched.S`: global TCB array protected by `g_sched_lock`,
  per-CPU `g_current_task[8]`, per-CPU idle TCBs and IRQ stacks. New tasks
  pick the least-loaded online CPU; `task_yield` checks the CPU's assigned
  READY tasks first and steals READY tasks from other CPUs when idle
  (load balancing). Affinity hints are set with `sched_set_affinity` /
  `sched_pin_cpu`.
- `hal/gic_hal.S`, `kernel/irq/irq.S`: per-CPU GICC init, SGI 0 reschedule
  IPIs (`gic_send_ipi`), and SGI handling that marks the target CPU for
  rescheduling and counts IPIs.
- `kernel/smp/smp.S`: secondaries join the scheduler via `smp_sched_start`;
  idle cores park in `wfi`. Production `PLATFORM_MT6795` boots call
  `smp_init` and release secondaries after creating the shell and AI
  supervisor; the shell prefers CPU0, supervisor CPU1, and the LLM daemon
  CPU2.
- `tests/unit/test_smp_sched.sh`: boots the `-DSMP_SCHED` image with
  `-smp 4` and verifies four CPU-bound workers run concurrently on four
  distinct CPUs with all three cross-core IPIs delivered and no faults.

## Related Research

- `reference/os-design-research/CPU Scheduling in Operating Systems - GeeksforGeeks.html`
- `reference/os-design-research/Multithreading in OS - Different Models - GeeksforGeeks.html`
- `reference/os-design-research/Operating system based Virtualization - GeeksforGeeks.html`

## Dependencies

- Depends on: P0-02 preemptive scheduler
- Depends on: P0-04 synchronization primitives (per-core queue locking)
- Depends on: P0-03 multithreading
- Blocks: production performance, LLM inference speed

## Notes for Implementation

- Start with global run queue + spinlock (simple, correct), then optimize to per-core queues
- PSCI `CPU_ON` for secondaries (already partially in `smp.S`)
- GIC redistributor for SPI routing across cores (GIC-400 at 0x10221000)
- Do NOT implement complex scheduler affinity initially — round-robin across cores is fine
