# #178 (Phase 2c) — Implement `page_in(va, fault_addr)` demand‑paging fault handler

## Context
When a user process accesses a mapped but not resident page (PTE present in user space but the frame is not in the free list), the EL0 fault (`el0_fault`) must load the page from swap via AINA‑FS and map it lazily.

## Tasks
1. In `kernel/el0.S`, rewrite `el0_fault` to:
   - Read ESR_EL1 → determine if SVC (SVC=0x15). If not an SVC, treat as data/instruction abort.
   - Read FAR_EL1 for faulting address.
   - Walk page tables using `page_table_walk()`; locate PTE for the faulting VA.
   - If PTE exists but the "resident" bit / block is clear and the frame is not in the current task's free list → call `page_in(va)`.
   - Otherwise (no PTE or PTE absent) → kill task (existing behavior).
2. `page_in(va, fault_addr)`:
   - Compute physical VA = va + offset of page in table.
   - Use `afs_read_file("/swap/pagefile.swp", ...)` to read the page bytes into a buffer.
   - Map the page with `user_map_page(task_id, phys_va, pa, flags)` where PA points to the file offset.
   - Return success (mapped VA).

## Files
- `kernel/el0.S` — updated `el0_fault`.
- `hal/mmu_hal.S` — helper `page_in` calls (or inline AFS read).

## Acceptance
- Accessing a previously unmapped page triggers a page‑in fault, which loads the page from `/swap/pagefile.swp` and maps it.
- Unmapped pages still cause a SIGSEGV/kill path when no PTE found.
