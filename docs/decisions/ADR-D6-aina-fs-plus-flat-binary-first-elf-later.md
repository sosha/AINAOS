# ADR D6 — AINA-FS + flat binary first, ELF later

**Status:** Accepted  
**Source:** PLAN-2026-11-28 decision log  

## Context
Simpler in assembly; enough for v1.

## Decision
Build the user-space file system (AINA-FS) and the flat binary first. Move to full ELF linking after initial validation.

## Rationale
Assembly simplifies the FS implementation and allows simpler verification; ELF can be produced later once the flat path works.

## Consequences
- Flat EL0 binary linked at fixed VA `0x4000000000` (slab base).
- Changing USER_VA_BASE requires relinking all flat binaries (no PIC/relocation).

## Related
- D6 (same)
- AUDIT_ADDENDUM.md (VA mapping details)