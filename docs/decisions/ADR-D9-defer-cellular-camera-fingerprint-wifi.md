# ADR D9 — Defer cellular/camera/fingerprint/WiFi until after Demo MVP

**Status:** Accepted  
**Source:** PLAN-2026-11-28 decision log  

## Context
Priorities: boot + background LLM + Slab-Metro GUI Harness first; hardware post-demo via morluto/rea and Halium-wrapping research.

## Decision
Defer cellular, camera, fingerprint, WiFi until after the Demo MVP. Focus on the core boot chain, LLM pipeline, and GUI harness.

## Rationale
Funding demo hinges on BLU Pure XL residency proof. Hardware features (cellular, camera, fingerprint, WiFi) will be tackled later using Halium/wrappers.

## Consequences
- Blocks issues #195, #196, #197, #198, #199 (camera support NO-GO staged).
- Keeps scope tight for the demo milestone.