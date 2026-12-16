# Issue: Virtual Memory & Demand Paging for Model Weights

**Title:** Add demand paging and virtual memory for larger LLM models  
**Priority:** P1 (Important — production device with larger models)  
**Labels:** `memory`, `vm`, `llm`, `p1`  
**Target Device:** Production device (more RAM than BLU Pure XL), then backport  
**Status:** Open  

## Problem

AINAOS uses a flat identity MMU map with no demand paging, no swap, and no virtual memory. The research documents cover paging, virtual memory, page tables, TLB, page faults, and swap — none are implemented.

For a production device running larger models (3B+ parameters at 25 tok/s per the pitch), 3 GB is insufficient to keep all weights resident. Demand paging would allow swapping model layers in/out of RAM.

## Why This Matters for AINAOS

AINAOS is not general purpose, but the production device will run larger models than the BLU tuition device. Virtual memory with demand paging enables:
- Models larger than physical RAM
- Memory-mapped weight files from AINA-FS
- Per-process address spaces for userland isolation

## Acceptance Criteria

- [ ] Multi-level page tables (4 KB granule, 39-bit VA as in `PLAN.md §3.6`)
- [ ] Demand paging: page fault handler loads page from AINA-FS or swap
- [ ] Page replacement: LRU or clock algorithm
- [ ] Swap partition or compressed RAM (zRAM-like)
- [ ] `mmap` syscall for mapping weight files into user space
- [ ] TLB management: `tlbi` on context switch, ASID support
- [ ] Unit test: mmap a 50 MB file, access pages sequentially, verify page-ins

## Related Research

- `reference/os-design-research/Virtual Memory in Operating System - GeeksforGeeks.html`
- `reference/os-design-research/Page Replacement Algorithms - GeeksforGeeks.html`
- `reference/os-design-research/Memory Management in Operating System - GeeksforGeeks.html`

## Dependencies

- Depends on: P0-01 buddy allocator (page frames)
- Depends on: P0-08 personal data file system (backing store for pages)
- Blocks: production device with large models, per-process isolation

## Notes for Implementation

- Do NOT implement for BLU Pure XL demo — identity map is fine there
- Production device likely has more RAM; VM is for model size, not just RAM extension
- Keep it simple: single-level or two-level page table, no huge pages initially
