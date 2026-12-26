# ADR D2 — Assembly-only runtime; Python tooling

**Status:** Accepted  
**Source:** PLAN-2026-11-28 decision log  

## Context
The runtime must remain small, auditable, and assembly-controlled. Tooling (build scripts, image generators, symbol-table generators) can be higher-level.

## Decision
AINAOS runtime sources are assembly only (`.S` / `.S`-style assembly under `boot/`, `kernel/`, `hal/`, `fs/`). Python is used only for tooling scripts (`tools/mkbootimg.py`, `tools/extract_rom.py`, `tools/check_docs_links.py`, symtab generation).

## Rationale
Matches the repo's new purpose: keeps the kernel small and auditable. Python tooling accelerates image building without polluting the runtime binary.

## Consequences
- `make check` includes a `check-no-c` gate rejecting C sources in the payload.
- Python version: CI uses `python3`; local development uses `C:\Users\user\AppData\Local\Python\bin\python.exe` (the Windows Store `python` stub must not be used).