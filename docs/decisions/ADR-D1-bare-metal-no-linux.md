# ADR D1 — Bare-metal, no Linux kernel

**Status:** Accepted  
**Source:** PLAN-2026-11-28 decision log  

## Context
AINAOS is a runtime project whose thesis is control of the base layer: boot entry, memory layout, scheduling, AINA-FS, and the LLM harness should run directly on hardware or QEMU without an intermediate operating system managing scheduling and memory.

## Decision
AINAOS is bare-metal: no Linux kernel is bundled or built as part of the product. Python is used only for tooling (image building, linkers, symbol tables, mkbootimg), not for runtime.

## Rationale
Linux would be a scaffold, not the product. Keeping assembly-only runtime makes the kernel small, auditable, and directly controllable — matching the Demo MVP goal of proving residency on the BLU Pure XL.

## Consequences
- No Linux kernel source is part of the runtime tree (`boot/`, `kernel/`, `hal/`, `fs/` are assembly-only).
- Python tooling (`tools/`) handles build-time generation.
- `make check` verifies no C source sneaks into the runtime (`check-no-c` gate).
- QEMU-virt HAL is used for CI-level testing of the portable core.