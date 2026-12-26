# ADR D7 — Freeze `blu-xl/` as reference

**Status:** Accepted  
**Source:** PLAN-2026-11-28 decision log  

## Context
The Linux workspace (`blu-xl/`) defines the project but must not define the product.

## Decision
Preserve the Linux/blu-xl work as a reference branch; do not let it dictate the AINAOS design.

## Rationale
Keeps the existing Linux development without letting it influence the new bare-metal product direction.

## Consequences
- Submodule instructions in root README remain stale; update or remove.
- Host-specific paths like `[redacted-doc-path]/AINAOS-nvram-second-copy\` are local-only and should not appear in shared docs.