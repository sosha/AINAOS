# Issue: Preemptive/Priority Scheduler with Time Slices

**Title:** Replace cooperative round-robin with preemptive priority scheduler  
**Priority:** P0 (Critical — LLM daemon needs CPU guarantees)  
**Labels:** `scheduler`, `llm`, `performance`, `p0`  
**Target Device:** BLU Pure XL (MT6795, octa-core Cortex-A53), then production device  
**Status:** Open  

## Problem

`kernel/sched/sched.S` implements purely cooperative round-robin: tasks run until they call `task_yield()`. The timer IRQ (PPI 30) only ticks and re-arms; it never preempts (`irq.S` issue #96 explicitly states IRQs do not preempt the scheduler). 

For a personal intelligence device:
- The background LLM daemon must run continuously without blocking the shell or GUI
- A runaway user task can starve the LLM daemon, making the assistant unresponsive
- UI touch events must be handled with low latency even if a background task is compute-bound
- The octa-core A53 should be usable — currently only core 0 runs; secondaries are parked

## Why This Matters for AINAOS

AINAOS runs a local LLM as the primary intelligence layer. If a shell script or user app monopolizes CPU, the assistant becomes unresponsive — defeating the purpose of a personal assistant. Preemption with priorities ensures the LLM daemon, input handling, and UI compositing get guaranteed CPU time.

## Acceptance Criteria

- [ ] Preemptive timer-driven scheduler: timer IRQ handler calls `task_yield()` or directly switches to next READY task
- [ ] Time slices (quantum) per task, configurable (default 10–50 ms)
- [ ] Task priorities: LLM daemon = highest, input/UI = high, shell = normal, background = low
- [ ] Priority-based selection: highest-priority READY task runs first; round-robin within same priority
- [ ] Context switch saves/restores full state including NEON registers (already partially in `sched.S`)
- [ ] SMP-ready: per-core run queues or at least safe secondary core bring-up via PSCI CPU_ON
- [ ] No priority inversion: simple priority inheritance or ceiling for mutex-protected resources
- [ ] Unit test: two CPU-bound tasks + one high-priority task; verify high-priority preempts within one quantum
- [ ] Idle task uses `wfi` and is woken by timer IRQ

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
