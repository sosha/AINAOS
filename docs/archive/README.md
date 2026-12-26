# AINAOS Documentation Archive

This directory holds **historical and superseded** documentation that is no longer
part of the active docs tree. The material is preserved for provenance and
reference, but should **not** be used as current guidance.

## Structure

| Subdirectory | Contents |
|---|---|
| `PLAN-2026-11-28.md` | The original consolidation plan (PLAN.md moved here), including the decisions log (D1–D11) |
| `pitch.md` | Original project pitch |
| `archive/refactor-2026-12/` | Docs moved out during the refactor-2026-12 cleanup (`AUDIT_PHASE1.md`, `AUDIT_ADDENDUM.md`, `PORTING.md`) |
| `archive/forensics-2026-11/` | Historical hardware forensic reports from 2026-11 (bringup trace, corrected master report, forensic correction) |
| `archive/superseded/` | Superseded artifacts (flash-checklist, restore, panel-init, issue_80, usb-phase3-blocker, virtual-memory-design, bringup-story, flash-kernshell-timingsfix.sh, RESEARCH_GAPS-2026-12-18.md) |
| `archive/issues/` | Archived issue-spec files (the 27 issue files and P0/P1/P2 specs: 178-*, P0-01…P2-17) |

## Usage rule

- For current design decisions, see `docs/decisions/` (ADRs D1–D11 from PLAN.md).
- For current operational guidance, see `docs/operations/`.
- For current safety guidance, see `docs/safety.md`.
- For current evidence, see `docs/evidence/`.
- The archive is intentionally **not** linked from `docs/README.md` as active
  documentation; it exists for provenance only.