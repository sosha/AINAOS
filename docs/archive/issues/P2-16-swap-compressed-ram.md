# Issue: Swap / Compressed RAM (zRAM-like)

**Title:** Implement compressed RAM swap for memory pressure  
**Priority:** P2 (Nice to have — post-production polish)  
**Labels:** `memory`, `swap`, `performance`, `p2`  
**Target Device:** Production device  
**Status:** Open  

## Implementation progress (2026-12-25)

- Added a 1 MiB bounded compressed-RAM swap tier: 2,048 slots with 512 bytes
  reserved per slot, using byte-run RLE. The shared 4,096-slot index range
  reserves its upper half for disk-backed pages.
- Pages that do not fit their RLE slot, and pages allocated in the disk tier,
  use the existing AINA-FS swap file. Slot release clears compressed metadata.
- This does not yet implement pressure-driven background reclaim or the
  allocate-beyond-RAM stress criterion. The issue remains open until those are
  integrated and exercised.

## Problem

AINAOS has no swap or compressed RAM. When memory is full, allocations fail. The research covers page replacement and virtual memory, but AINAOS has neither implemented yet.

## Why This Matters for AINAOS

If the production device runs multiple services plus an LLM, memory pressure is likely. Compressed RAM (zRAM-like) avoids slow eMMC swap while extending effective memory.

## Acceptance Criteria

- [ ] Compressed block device in RAM (LZ4 or simple RLE)
- [ ] Swap to eMMC partition when RAM + compressed RAM exhausted
- [ ] Page-out daemon: compress and evict cold pages under pressure
- [ ] Unit test: allocate beyond physical RAM, verify system doesn't crash

## Related Research

- `reference/os-design-research/Virtual Memory in Operating System - GeeksforGeeks.html`
- `reference/os-design-research/Page Replacement Algorithms - GeeksforGeeks.html`
- `reference/os-design-research/Secondary Memory - GeeksforGeeks.html`

## Dependencies

- Depends on: P1-11 virtual memory / demand paging
- Blocks: nothing critical

## Notes for Implementation

- Very low priority — embedded devices with 3+ GB rarely need swap
- If implemented, keep compression simple (RLE or fixed dictionary)
