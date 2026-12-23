# #178 (Phase 2a) — Extend buddy allocator with page‑frame metadata and clock algorithm

## Context
The buddy allocator in `kernel/mm/buddy.S` currently returns physical frames for allocations. Issue #178 requires per‑frame metadata to support demand paging: PA, refcount, flags (PRESENT/ACCESSED/DIRTY/SWAPPED/FILE_BACKED), swap offset, file inode/offset, and the clock list next pointer.

## Tasks
1. Add a page‑frame metadata array (one entry per buddy frame):
   - `pa` (physical address)
   - `ref_count`
   - `flags` bitfield
   - `swap_offset`
   - `file_inode` / `file_offset` (for file‑backed pages)
   - `clock_next` (index of next frame in the clock list)
2. Implement a circular clock list of frame indices; a hand (pointer) selects the next candidate.
3. Implement the clock algorithm:
   - On access (translation fault with PTE present but not resident): set ACCESSED, advance hand.
   - On eviction: if ACCESSED set → clear ACCESSED and advance hand; otherwise evict the frame.
4. Hook `page_out(victim_frame)`: write dirty pages to the swap file, update PTEs (clear present/resident bits), push frame back to the free list.

## Files
- `kernel/mm/buddy.S`
- New header/source if needed: `kernel/mm/pageframe.S` / `include/pageframe.h`

## Acceptance
- Clock replacement is O(1) and correct for sequential access patterns.
- Evicted dirty frames are written to the swap file (see sub‑issue for swap file).
- Unit test: allocate > physical frames, touch sequentially, verify replacement works.
