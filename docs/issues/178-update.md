# #178 — Virtual Memory & Demand Paging for Model Weights (Update)

**Status:** In progress — partial implementation landed, remaining phases tracked below.

## What is implemented so far

- [x] 3‑level page‑table constants and `page_table_walk`, `user_map_page`, `user_unmap_page` in `hal/mmu_hal.S`
- [x] Per‑task L0/L1/L2 table pools and bitmaps
- [x] ASID = task_id stored in TCB; `tlbi vaae1is` used in context switch (`kernel/sched/sched.S`)
- [x] `SYS_MMAP = 37` dispatch and `sys_mmap` in `kernel/syscall.S`
      (validates VA in `USER_MMAP_BASE..USER_MMAP_END`, page‑aligned length, maps via `user_map_page`)
- [x] `ENOMEM = -12` added to `kernel/syscall.S`
- [x] Duplicate `.rodata`/self‑test sections removed from `kernel/el0.S`
- [x] Draft unit test `tests/unit/test_mmap_demand_paging.sh`
- [x] Design document `docs/virtual_memory_design.md`

## Known blockers

- [ ] `hal/mmu_hal.S` build error: `orr x*, x*, #TABLE_DESC_ATTR` — immediate out of range.
      The constant `0x1C3` is not encodable as a rotated‑12‑bit ORR immediate.
      Fix: load `0x1C3` into a register (`movz x25, #0x1C3`) and `orr` with the register.
- [ ] Duplicate `.equ TCB_TASK_ID` and duplicate `str …, #TCB_TASK_ID` lines in `kernel/sched/sched.S`
      introduced during ASID refactor; needs cleanup.

## Remaining phases (tracked as sub‑issues)

1. **Phase 2a — Page‑frame metadata + clock list** (`kernel/mm/buddy.S`)
2. **Phase 2b — Swap file `/swap/pagefile.swp` via AINA‑FS** (`fs/ainafs/ainafs.S`)
3. **Phase 2c — `page_in()` demand‑paging fault handler** (`kernel/el0.S` / `hal/mmu_hal.S`)
4. **Phase 2d — `page_out()` clock eviction + swap write‑back** (`kernel/mm/buddy.S`)
5. **Phase 3 — Full `el0_fault` demand‑paging decision** (`kernel/el0.S`)
6. **Phase 6 — Complete unit test** (`tests/unit/test_mmap_demand_paging.sh`)

## Acceptance criteria

| Criterion | Status |
|---|---|
| Multi‑level page tables (4 KB, 39‑bit VA) | ✅ implemented |
| Demand paging (`page_in` on fault) | ⬜ |
| Clock page replacement | ⬜ |
| AINA‑FS swap file | ⬜ |
| `mmap` syscall | ✅ implemented |
| ASID‑tagged TLB (`tlbi vaae1is`) | ✅ implemented |
| Unit test (50 MB mmap, sequential, page‑ins) | ⬜ |
