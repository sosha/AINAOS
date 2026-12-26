# #178 (Phase 3) — Full EL0 fault handler demand‑paging decision

## Context
The current `el0_fault` in `kernel/el0.S` only logs ESR/FAR and kills the task (task_exit with fault code). It must be rewritten to distinguish:
- Translation fault / page‑not‑resident (demand page → `page_in`)
- Permission fault / unmapped region (kill task → `task_exit`)

## Tasks
1. Rewrite `el0_fault` in `kernel/el0.S`:
   - Read ESR_EL1 and FAR_EL1 at entry.
   - If EC == SVC (0x15) → route to `el0_svc` (existing).
   - Otherwise check fault type:
     - Translation fault (level 0–3) → FAR_EL1 holds faulting VA.
     - Permission fault → kill task.
   - If faulting VA is inside `USER_MMAP_BASE..USER_MMAP_END` and PTE present but not resident → `page_in(va)`.
   - Else → `task_exit` + `task_yield`.
2. Preserve existing logging (Esr/Far UART output and expdb).
3. After `page_in` succeeds, return to EL0 via `eret`; do not schedule away.

## Files
- `kernel/el0.S` — rewritten `el0_fault`.
- Depends on: Phase 2c (`page_in`) and Phase 2b (swap file).

## Acceptance
- Demand‑paged page‑in works on fault in user mmap region.
- Invalid kernel accesses still kill the task and log diagnostic output.
