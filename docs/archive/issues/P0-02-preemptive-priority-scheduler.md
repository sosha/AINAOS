# Issue: Preemptive/Priority Scheduler with Time Slices

**Title:** Replace cooperative round-robin with preemptive priority scheduler  
**Priority:** P0 (Critical — LLM daemon needs CPU guarantees)  
**Labels:** `scheduler`, `llm`, `performance`, `p0`  
**Target Device:** BLU Pure XL (MT6795, octa-core Cortex-A53), then production device  
**Status:** Open  

## Problem

The original scheduler was cooperative round-robin. The current implementation adds timer-driven preemption for EL0 tasks and fixed-priority selection. Kernel EL1 execution remains cooperative until kernel and driver critical sections can safely be preempted.

For a personal intelligence device:
- The background LLM daemon must run continuously without blocking the shell or GUI
- A runaway user task can starve the LLM daemon, making the assistant unresponsive
- UI touch events must be handled with low latency even if a background task is compute-bound
- The octa-core A53 should be usable — currently only core 0 runs; secondaries are parked

## Why This Matters for AINAOS

AINAOS runs a local LLM as the primary intelligence layer. If a shell script or user app monopolizes CPU, the assistant becomes unresponsive — defeating the purpose of a personal assistant. Preemption with priorities ensures the LLM daemon, input handling, and UI compositing get guaranteed CPU time.

## Acceptance Criteria

- [x] Timer-driven preemption for EL0 tasks: the timer handler yields to another READY task when a higher-priority task appears or an equal-priority peer's quantum ends
- [x] Per-task configurable time slices through `task_set_timeslice_ms` (10–1000 ms; default 20 ms)
- [x] Fixed task priorities: LLM daemon highest, user/UI tasks high, kernel/shell tasks normal, memory service background
- [x] Priority-based selection: highest-priority READY task first; round-robin within equal priority
- [x] IRQ frame preserves x0–x30, Q0–Q31, FPSR, and FPCR on the interrupted task's kernel stack
- [x] SMP-ready shared run queue with scheduler locking, affinity, per-CPU current-task state, and secondary bring-up through the existing PSCI CPU_ON path
- [x] No priority inversion for contended mutexes: waiter priority is donated to the owner and restored on unlock
- [x] Unit test: a delayed highest-priority EL0 task wakes from the timer and preempts a CPU-bound background EL0 task
- [x] CPU0 and secondary idle loops use `wfi` and are woken by timer IRQs

## Related Research

- `reference/os-design-research/CPU Scheduling in Operating Systems - GeeksforGeeks.html`
- `reference/os-design-research/Multithreading in OS - Different Models - GeeksforGeeks.html`

## Dependencies

- Depends on: `kernel/irq/irq.S` timer handler must be allowed to yield/switch
- Depends on: P0-01 buddy/slab allocator (for per-core queues, TCB expansion)
- Blocks: LLM daemon responsiveness, GUI frame rate, all concurrent device operation

## Notes for Implementation

- Keep cooperative path as fallback for very early boot (before timer is up)
- `task_sleep()` with `wake_ns` already exists — integrate with preemption (timer wakes sleepers)
- Do NOT implement full CFS or multilevel feedback queue — keep it simple: fixed priorities + round-robin within priority
- Octa-core A53: start single-core, add secondary cores after preemption is stable
