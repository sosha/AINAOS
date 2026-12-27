# Beta Refactor Strategy (`beta` branch)

This document defines the binding engineering contracts for the modular AINAOS refactor on the protected `beta` branch.

## 1. Single-Image Policy: `diag` Is a Flag, Not a Fork

- **One** codebase, **one** boot path, **one** image layout.
- `DIAG=0` (default, `demo`) or `DIAG=1` (`diag`) sets only the compile-time default value of `g_diag_default`.
- At runtime, `diag_init()` sets `g_diag_mode` if **either**:
  - `g_diag_default == 1`, OR
  - the configured boot key is held during early boot (e.g., Volume Down), OR
  - a boot parameter requests `diag`.
- Diagnostics (verbose expdb logging, optional early framebuffer stripes, UART debug CLI, `llm bench`) are gated on `g_diag_mode` inside the **same compiled binary**. Never add divergent `#ifdef` code paths that `demo` does not compile.

## 2. On-Screen Build / Image Stamp

Every build generates `build/build_stamp.inc` via `tools/gen_build_stamp.py` containing:
- Version label (e.g., `beta`)
- Short Git SHA (plus `-dirty` if local edits exist)
- Target platform (`qemu` or `mt6795`)
- Default mode (`demo` or `diag`)
- UTC build timestamp

During development, the stamp is rendered on the **boot splash** and in the corner of the **`āinaUI` home screen** so the screen always identifies exactly what image is running.

## 3. `kernshell` Sunset Criteria (Hard Deletion Gate)

`kernshell` (and the `kshellimg` target) is a temporary fallback only. It **must be deleted in the exact same commit** once **all three** criteria pass on the unified image on the BLU Pure XL:

1. **Boot stability:** Unified image boots cleanly to the `āinaUI` home screen **10 times in a row** on device (zero hangs, zero alignment faults, clean `expdb`).
2. **Daemon resilience:** `stoundi_daemon` **respawns cleanly after a deliberate kill/crash**, and `āinaUI` reconnects and completes a follow-up query.
3. **Diagnostics parity:** **`llm bench` runs from `diag` mode** on the unified image (same binary, runtime `diag` flag) and reports repeatable tok/s and KV cache stats.

Do not defer deletion to a follow-up PR once all three boxes are checked.

## 4. Branding Rules

- **GUI framework / shell:** **`āinaUI`** (ASCII identifiers in code: `ainaui_*`).
- **LLM assistant app:** **`Stoundi`** (ASCII identifiers in code: `stoundi_*`).
- Active code, UI strings, tests, and active docs must not use third-party GUI names (`Metro UI`, `Slab-Metro`, `WP7`, `Lumen OS`, `Lumen HOME`) or `AINA LLM`.
- `docs/archive/` remains immutable historical record.

## 5. GitHub Workflow for `beta`

- All changes land via PR targeting the protected **`beta`** branch with CI `build` green.
- Do **not** push directly to `beta` or `main`.
- GitHub only auto-closes `Fixes #N` on the default branch (`main`). For PRs targeting `beta`, write `Completes #N (on beta)` and close the issue upon merge.
- Keep `beta` issues labeled `branch/beta` under the `Beta — Modular Refactor (āinaUI + Stoundi)` milestone; do not cross-reference `main` issues.
