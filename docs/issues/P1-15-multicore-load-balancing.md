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

- [ ] Per-core run queues (or global queue with locking)
- [ ] Load balancing: move tasks from overloaded to idle cores
- [ ] CPU affinity hints: LLM daemon pinned to specific core(s), GUI on another
- [ ] Inter-processor interrupts (IPI) for cross-core rescheduling
- [ ] Secondary cores parked in `wfi` when idle
- [ ] Unit test: 4 CPU-bound tasks distributed across 4 cores, verify all run concurrently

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
