# ADR D10 — BLU demo proves residency, not LLM performance

**Status:** Accepted  
**Source:** PLAN-2026-11-28 decision log  

## Context
Honest alignment with `pitch.md` and hardware evidence.

## Decision
The demo validates that the device resides on MT6795; LLM performance is secondary to proving physical presence.

## Rationale
If the demo doesn't prove residency, drop it and move display work to a better-documented device. Record the decision per exit criteria.

## Consequences
- Exit criteria: written feasibility report with measured progress; modem/audio works OR clear drop decision.
- Tracks issue #230 (Camera support - staged NO-GO).