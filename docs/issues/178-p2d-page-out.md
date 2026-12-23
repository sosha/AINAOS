# #178 (Phase 2d) — Implement `page_out(victim_frame)` clock eviction

## Context
The clock page replacement algorithm needs an eviction routine that writes dirty victim pages back to the swap file and updates the page tables so the freed frame can be reused by `page_in`.

## Tasks
1. Implement `page_out(victim_frame)` in `kernel/mm/buddy.S` (or `kernel/mm/pageframe.S`):
   - If frame is dirty (DIRTY flag set):
     - Write the page contents to `/swap/pagefile.swp` via `afs_write_file` at the frame's `swap_offset`.
     - Clear DIRTY flag.
   - Update the corresponding PTEs to mark the frame as "not resident" (clear present/resident bit) or unmap it via `user_unmap_page`.
   - Push the freed frame back to the buddy allocator's free list.
   - Remove the frame from the clock list, update `clock_next` of the previous frame to skip it.
2. Wire `page_out` into `page_in`:
   - If `page_in` cannot get a free frame from the buddy allocator, call `page_out` on the frame selected by the clock hand, then retry.

## Files
- `kernel/mm/buddy.S` — clock list and `page_out`.
- `fs/ainafs/ainafs.S` — `afs_write_file` for swap.

## Acceptance
- Eviction of a dirty frame writes its contents to `/swap/pagefile.swp` and it can be re‑read correctly.
- Frame is returned to the free list and can be reused by `page_in`.
