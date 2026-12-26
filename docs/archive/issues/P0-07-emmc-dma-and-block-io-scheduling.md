# Issue: eMMC DMA and Block I/O Scheduling

**Title:** Add DMA transfers and block I/O scheduler for eMMC (MSDC0)  
**Priority:** P0 (Critical — stage-2 loading, LLM weight loading, performance)  
**Labels:** `storage`, `mmc`, `dma`, `performance`, `p0`  
**Target Device:** BLU Pure XL (MT6795, MSDC0 0x11230000), then production device  
**Status:** Open  

## Problem

AINAOS eMMC driver uses PIO (programmed I/O) single/multi-block reads only — no DMA. The research documents cover disk scheduling algorithms (SSTF, SCAN, C-SCAN, LOOK, C-LOOK, elevator) and spooling vs buffering — none are implemented. For a device loading multi-MB LLM weights from eMMC, PIO is too slow and blocks the CPU.

## Why This Matters for AINAOS

LLM weights may be several megabytes. Loading them via PIO means the CPU copies every byte, blocking inference and UI. DMA allows the CPU to continue running while eMMC transfers data. A block I/O scheduler (even simple SCAN/elevator) merges adjacent requests and reduces eMMC wear and latency.

## Acceptance Criteria

- [ ] DMA mode for MSDC0: descriptor-based transfers, interrupt on completion
- [ ] Block request queue: `submit_bio(block, buffer, size, read/write)`
- [ ] Simple elevator/SCAN scheduler: sort pending requests by LBA, merge adjacent
- [ ] DMA-aware memory: allocate DMA-safe buffers (physically contiguous, via buddy allocator)
- [ ] Asynchronous block read/write with callback
- [ ] PIO fallback if DMA fails (graceful degradation)
- [ ] Unit test: read 1 MB from eMMC via DMA, verify data integrity
- [ ] Performance: block read throughput > PIO baseline (measure and document)

## Related Research

- `reference/os-design-research/Disk Scheduling Algorithms - GeeksforGeeks.html`
- `reference/os-design-research/Spooling vs Buffering - GeeksforGeeks.html`
- `reference/os-design-research/Secondary Memory - GeeksforGeeks.html`

## Dependencies

- Depends on: P0-01 buddy allocator (DMA buffer allocation)
- Depends on: P0-04 synchronization primitives (queue access from IRQ and task context)
- Depends on: P0-05 complete hardware drivers (MSDC0 registers)
- Blocks: LLM weight loading speed, stage-2 fast loop, all storage operations

## Notes for Implementation

- MSDC0 supports 8-bit bus and high-speed timing — enable after stable PIO
- DMA descriptors in physically contiguous memory (buddy allocator, order aligned)
- No complex queueing (CFQ, deadline) — simple elevator is enough for embedded
- eMMC wear leveling handled by the device itself; AINAOS just issues reads/writes
