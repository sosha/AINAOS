# AINAOS Modular Refactor Plan (`beta` branch)

> **Scope:** Refactor ~66.7 KLOC of AArch64 assembly on protected `beta` into a clean, modular, portable OS with reusable libraries and strict driver/platform boundaries.
> **Language (LOCKED):** Pure AArch64 assembly runtime + Python tooling ([ADR-D2](decisions/ADR-D2-assembly-only-runtime-python-tooling.md), `make check-no-c` stays green).
> **Branding (LOCKED):**
> - **LLM app:** **`Stoundi`** (ASCII identifiers: `stoundi_*`)
> - **GUI:** **`āinaUI`** (ASCII identifiers: `ainaui_*`; replaces third-party names in active code/docs; adds `U+0100–0101` glyph support)
> **LLM strategy (LOCKED):** **Both** a tiny embedded GGUF fallback model inside `boot.img` **and** real GGUF `Q4_K_M` models loaded from eMMC via the exact same pluggable `lib/gguf` + `lib/ggml_neon` pipeline:
> - `gemma-3-270m-it-Q4_K_M.gguf` — 241.39 MB (primary real demo model)
> - `qwen2.5-0.5b-instruct-q4_k_m.gguf` — 468.64 MB
> - `tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf` — 637.81 MB
> **Strategy & sunset contract:** See [beta-strategy.md](beta-strategy.md).

![AINAOS Modular Architecture Diagram](assets/beta-architecture.svg)

## 1. Empirical Audit Summary

Measured on `beta` at baseline `e281e62`: **85 assembly files, ~66,729 lines**.

- **Top monoliths:** `kernel/shell/shell.S` (4,998), `gui/logic/fb_ui_logic.S` (4,572), `hal/mmc_hal.S` (3,716), `fs/ainafs/ainafs.S` (3,434), `kernel/syscall.S` (3,015), `user/sh/sh.S` (2,821), `gui/bridge/fb_ttf.S` (2,803), `hal/i2c_hal.S` (2,526), `boot/start.S` (1,748), `user/llm_daemon.S` (810 — mixes EL0 daemon & kernel host code).
- **Circular cross-layer `bl` calls:** `boot` calls into every layer; `kernel` ↔ `gui`; `hal` ↔ `gui`; `user` ↔ `gui`; `hal` ↔ `fs`; `platform` calls up into `gui` and `kernel`.
- **Platform `#ifdef` leaks (`PLATFORM_MT6795` / `UART_*`):** 57 in `hal/`, 37 in `kernel/`, 24 in `boot/`, 2 in `gui/`, only 1 in `platform/`.
- **Hardware lessons from [bringup log](operations/bringup/log.md):**
  - Shared `g_touch_prev_down` swallowed taps → fixed by SPSC input queue (`lib/ring.S` + `kernel/input/input_core.S`).
  - `ldr x` on 32-bit `g_fb_stride` / register clobber → fixed by width-tagged `.inc` structs.
  - Unpadded `.bss` tripped `SCTLR_EL1.A` on silicon → fixed by `.balign 8` + `tools/check_bss_align.py`.
  - Tail-branch `b.eq` in `ui_tap` crashed `screen_11_tap` → fixed by table-driven `blr` dispatcher (`screen_mgr.S`).
  - `el0_fault` left `DAIF.I` masked across `task_yield` → fixed by `sched_yield_safe`.
  - `DISP_PWM0` does **not** dim the S6E3HA0 AMOLED → needs DSI commands (`0x51`/`0x53`/`0x55`, `0x28`/`0x10`) behind `panel_ops`.
  - Wrong-image flashing confusion → fixed by single `diag` flag + on-screen build stamp + written `kernshell` sunset criteria.

## 2. Target Hardware & Memory Reality (BLU Pure XL / MT6795)

From [memory.md](architecture/memory.md) and [PARTITION_MAP.md](hardware/truth/PARTITION_MAP.md):

- **RAM (3 GB nominal):**
  - Primary System RAM region 1: **`0x40000000 – 0xEBFFFFFF` = `0xAC000000` B = 2.6875 GiB** (confirmed).
  - Secondary System RAM region 2: **`0xF0200000 – 0xF1FBFFFF` = ~29.75 MiB** (confirmed).
  - All three real GGUF models (241 MB, 469 MB, 638 MB) plus KV cache and OS fit comfortably in RAM.
- **Storage vs. `boot` partition:**
  - `boot` (`mmcblk0p7`): **16 MiB** → kernel + `āinaUI` + `stoundi_daemon` + tiny embedded GGUF fallback.
  - `cache` (`mmcblk0p16`): **424 MiB** → safe partition for `gemma-3-270m-it-Q4_K_M.gguf` (241.4 MiB) without touching Android `userdata`.
  - `userdata` (`mmcblk0p17`): **56.3 GiB** → holds all three models for full demo / production.
- **CPU:** 8× Cortex-A53 (**ARMv8.0-A**, no `SDOT`). `lib/ggml_neon/` uses A53-safe NEON behind a dispatch vtable so production SoCs can plug in `SDOT`/`I8MM`/`SME`.

## 3. Target Layered Architecture

Strict downward-only dependencies:

- `include/` — `.inc` ABI contracts & macros (`asm_macros`, `errno`, `syscall_abi`, `stoundi_abi`, `gguf_abi`, `input_abi`, `fb_abi`, `ops`, `board_desc`, `theme`).
- `lib/` — zero-dependency reusable libraries (`str`, `mem`, `fmt`, `crc`, `ring`, `math`, `utf8`, `gguf`, `ggml_neon`, `tokenizer`, `llm_arch`).
- `platform/<board>/` — ONLY location containing SoC/board addresses and bindings (`qemu/`, `mt6795/`, future production board).
- `drivers/` — reusable bus and device drivers behind `*_ops` vtables (`bus`, `uart`, `timer`, `irq`, `display`, `input`, `storage`, `power`, `usb`).
- `kernel/` — portable core with zero `PLATFORM_*` `#ifdef`s (`arch/aarch64`, `boot_main`, `mm`, `sched`, `sync`, `ipc`, `cap`, `el0`, `win`, `input`, `log`, `power`, `diag`, `syscall`).
- `fs/` — minimal VFS + AINA-FS + overlay consuming `block_ops`.
- `gui/` — `āinaUI` core, reusable widgets (`label`, `button`, `card`, `slider`, `status_bar`, `keyboard`), table-driven `screen_mgr`, small `screens/*.S`.
- `user/` — pure EL0 services (`init`, `sh`, `stoundi_daemon`, `memsvc`, `appdemo`).

## 4. Phased Roadmap (Milestones 1–7, Bare Minimum 1–5)

| Phase | Milestone | Scope |
|---|---|---|
| **Phase 0** | Foundation | Architectural CI guardrail scripts, build stamp generator, `beta-strategy.md` (`diag` flag + `kernshell` sunset contract) |
| **Phase 1** | Foundation | `include/` ABI headers, canonical `stoundi_abi.inc`, RAM doc typo fixes, zero-dep `lib/` |
| **Phase 2** | Foundation | `platform/{qemu,mt6795}` `memmap.inc` + `g_board_desc`, `drivers/` split behind `*_ops` vtables, zero `PLATFORM_*` in core |
| **Phase 3** | **M1** | Clean `entry.S` + `boot_main.S`, selftests in `tests/harnesses/`, runtime `diag` flag, `sched_yield_safe` + 3 GB arenas, decouple `shell.S` |
| **Phase 4** | **M1–M3** | SPSC `input_core.S`, `fb_draw` + `font_ttf` (`U+0100–0101` `ā`), build stamp on splash + home corner, HW verify M1–M3 |
| **Phase 5** | **M2–M4** | `āinaUI` widgets, `screen_mgr.S`, split `fb_ui_logic.S`, full rebrand → `āinaUI` & `Stoundi`, HW verify M4 |
| **Phase 6** | **M5** *(MVP)* | Inspect real GGUF models, `lib/gguf`, `lib/ggml_neon`, `lib/tokenizer`, `lib/llm_arch`, pure EL0 `stoundi_daemon`, HW verify M5, **delete `kernshell`** |
| **Phase 7** | **M6–M7** | DSI S6E3HA0 `panel_ops` (brightness/blank/sleep/wake) + ordered `kernel/power.S` shutdown via `power_ops` |
| **Phase 8** | Handoff | Hard CI architectural gates + `docs/PORTING.md` + updated `docs/STATUS.md` |

## 5. Non-Negotiable Rules on `beta`

1. Pure AArch64 assembly runtime; Python tooling only (`check-no-c` stays green).
2. One responsibility per file (~500 line soft cap, data tables excepted).
3. AAPCS64 strictly; table-driven `blr` dispatch (no tail-branch across caller frames).
4. Width-explicit struct offsets (`_U32`/`_U64`) in `include/*.inc`.
5. Aligned globals enforced by `tools/check_bss_align.py`.
6. Zero `PLATFORM_*` or board addresses outside `platform/`.
7. Zero `*_SELFTEST` `#ifdef`s in production runtime files (harnesses in `tests/harnesses/`).
8. `diag` is a single flag / runtime boot trigger, **never** a forked build.
9. Active code/docs use **`āinaUI`** and **`Stoundi`** only (ASCII identifiers: `ainaui_*`, `stoundi_*`).
10. Delete `kernshell` in the exact commit where all 3 sunset criteria pass.
