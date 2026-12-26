# ADR D11 — Slab-Metro GUI (`docs/gui-spec.md`, #117)

**Status:** Accepted  
**Source:** PLAN-2026-11-28 decision log  

## Context
Windows Phone 7 Metro visual language + Lumen OS 2 capability registry.

## Decision
Retire "Slab-Metro" naming from active docs; use WP7 Metro active; Lumen HOME screen 6 is the current boot default (screen 5 reachable via `screen start`, Diagnostics screen 0).

## Rationale
Slab-Metro was historical code identifiers/comments. Active GUI uses WP7 Metro and Lumen HOME screens.

## Consequences
- Update `docs/gui/spec.md`, `docs/gui/toolkit.md`, `docs/gui/screens.md`.
- Remove old `general.md` content about frp/TWRP.
- `docs/safety.md` must reflect no-frp/no-d802 guidance instead of unsafe twrp-3.1.0-0-x2xtreme.img candidate.