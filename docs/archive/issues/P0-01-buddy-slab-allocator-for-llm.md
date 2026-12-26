# Issue: Implement Buddy/Slab Memory Allocator for LLM Working Set

**Title:** Implement buddy/slab memory allocator for LLM weights, KV cache, and user slabs  
**Priority:** P0 (Critical — blocks Demo MVP)  
**Labels:** `memory`, `llm`, `p0`, `hardware-specific`  
**Target Device:** BLU Pure XL (MT6795, 3 GB RAM), then production device  
**Status:** Open  

## Problem

AINAOS currently uses static arenas with no dynamic memory allocator. `PLAN.md §3.4` states: *"Static arenas; a page allocator and free-list come in Phase 2/3."* The research documents in `reference/os-design-research` cover buddy system allocation and memory management fundamentals — neither is implemented.

For a personal intelligence device running a local LLM, this is critical:
- LLM weights (int8, 1–10 MB range for a tiny model) need contiguous or nearly-contiguous physical memory
- KV cache grows dynamically with conversation length and must be allocated/freed per request
- User slabs already planned at >2 MB (`USER_SLAB_SIZE = 0x200000`) need a backing allocator
- Without a general-purpose allocator, the LLM daemon cannot load weights or manage inference memory safely

## Why This Matters for AINAOS

AINAOS is NOT a general purpose OS — it runs on specified devices. The BLU Pure XL has 3 GB of physical RAM (`0x40000000–0xEBFFFFFF`), but there is no allocator to carve it up safely between the kernel, framebuffer (~14.7 MB per buffer at 1440×2560×4), LLM weights/KV cache, and userland. A buddy system (or slab allocator on top of it) is the right fit for an embedded device with fixed, known memory layout.

## Acceptance Criteria

- [ ] Buddy allocator implementation in `kernel/mm/buddy.S` (or `kernel/mm/mm.S`)
  - Power-of-two block sizes from 4 KB up to 4 MB
  - `buddy_alloc(size)` / `buddy_free(ptr)` in assembly
  - Tracks free blocks via bitmaps or free lists per order
- [ ] Slab allocator for fixed-size objects (TCBs, IPC slots, fs inodes, buffer heads)
  - `kmem_cache_create`, `kmem_alloc`, `kmem_free`
- [ ] Integration with existing MMU identity map — allocations return physical addresses usable directly
- [ ] LLM daemon (`user/llm_daemon.S`) uses buddy allocator for its 4 MB state slab instead of hardcoded SHM mapping
- [ ] Unit test: allocate/free all block sizes, verify no leaks or corruption under QEMU
- [ ] Size budget: allocator code < 2 KB of `.text`

## Related Research

- `reference/os-design-research/Buddy System - Memory Allocation Technique - GeeksforGeeks.html`
- `reference/os-design-research/Memory Management in Operating System - GeeksforGeeks.html`
- `reference/os-design-research/Virtual Memory in Operating System - GeeksforGeeks.html`

## Dependencies

- Depends on: `kernel/mm/mmu.S` (identity map must be stable)
- Blocks: LLM weight loading, KV cache management, user slab >2 MB, all dynamic memory use

## Notes for Implementation

- Keep it simple: fixed max memory region (e.g., `0x50000000–0x5FFFFFFF` for userland/allocator heap), no NUMA, no hotplug
- No virtual memory — buddy works on physical addresses directly (embedded, single-address-space)
- Must be interrupt-safe: allocations from IRQ context use spinlocks or atomic ops
- Document every magic address with its source (DTB, PLAN.md, experiment)
