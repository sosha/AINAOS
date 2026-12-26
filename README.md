# AINAOS — Root Entry

This repository is a **documentation-first** consolidation of the AINAOS project.
All active documentation lives under `docs/`.

## Key references

- **docs/README.md** — Full navigation index and source-of-truth rules
- **docs/safety.md** — How to never hard-brick the Pure XL (or any MT6795)
- **docs/STATUS.md** — Current capabilities, gaps, and blockers
- **docs/decisions/** — Architectural Decision Records (ADRs D1–D11)

## Quick safety

- Never flash the preloader (keep it unchecked in SP Flash Tool).
- Capture NVRAM/IMEI to a local off-device copy before flashing (see `docs/safety.md` and `docs/evidence/device-backup-manifest.txt`).
- Only flash the `boot` partition; nothing else.
- Do not commit serial numbers, IMEIs, or binary blobs.

## Where to start

1. Read `docs/safety.md`.
2. Read `docs/STATUS.md` for current blockers.
3. Read `docs/evidence/README.md` for the evidence inventory.
