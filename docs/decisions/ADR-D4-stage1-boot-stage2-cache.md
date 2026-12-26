# ADR D4 — Stage 1 in `boot`, stage 2 in `cache`

**Status:** Accepted  
**Source:** PLAN-2026-11-28 decision log  

## Context
Fast iteration without reflashing the entire `boot` partition.

## Decision
Stage 1 of the image is built in `boot/` (payload + linker). Stage 2 moves the cache payload into `cache/` and links it at the load address before execution.

## Rationale
Allows incremental testing: build stage-1 image first, validate on QEMU, then stage-2 adds the cache payload and relinks.

## Consequences
- `make bootimg.py` produces `$(BUILD)/boot.img`.
- `stage2.py` links the cache payload (`fs/ainafs/ainafs_selftest.S`, etc.) at stage-2 load address.
- Full-kernel fault injection source list included via MMC_SRCS.

## Related
- D5 (QEMU-virt HAL for CI)
- D8 (No blobs or IMEIs in git)