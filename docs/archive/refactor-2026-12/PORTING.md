# AINAOS Porting Guide (Phase 2 structure)

Source of truth for the refactor: `docs/AUDIT_PHASE1.md` +
`docs/AUDIT_ADDENDUM.md`. The addendum's `file:line` citations refer to
the **pre-move** tree; the path map is:

| Pre-move (addendum) | Phase 2 location |
|---|---|
| `drivers/fb_ui.S` | `gui/logic/fb_ui_logic.S` |
| `drivers/fb_lk.S` (geometry/primitives/flush) | `gui/bridge/fb_hw_bridge.S` |
| `drivers/fb_lk.S` (probe/pattern/trigger) | `platform/mt6795/fb_lk_reuse.S` |
| `drivers/fb_font.S` / `drivers/fb_wordmark_data.S` | `gui/bridge/fb_font_hal.S` / `fb_wordmark_hal.S` |
| `drivers/{uart,gic,timer,mmc_mtk,i2c_mtk,kpd_mtk,led}.S`, `drivers/mmc_stub_qemu.S` | `hal/{uart,gic,timer,mmc,i2c,kpd,led}_hal.S`, `hal/mmc_stub_qemu.S` |
| `kernel/mm/mmu.S` | `hal/mmu_hal.S` |
| `platform/mt6795/init.S` | `platform/mt6795/platform_init.S` (+ new `platform/qemu/platform_init.S`) |

Runtime stays **AArch64 assembly only** (`.S`); Python is host tooling.

## Tree

```
boot/        entry, vectors, panic, linker.ld, stage1/stage2 (see dead-code note)
kernel/      sched, syscall, irq/, shell, expdb, gpt, cap, el0, smp
gui/logic/   fb_ui_logic.S        dashboard/console/tap logic (HAL client only)
gui/bridge/  fb_hw_bridge.S       g_fb_* globals, fb_info/fb_set_mode, primitives,
                                  fb_flush, gui_fb_* wrappers
             fb_font_hal.S        fb_draw_char/text/hex/dec/wordmark
             fb_wordmark_hal.S    generated wordmark bitmap data
hal/         uart_hal.S gic_hal.S timer_hal.S mmu_hal.S mmc_hal.S
             mmc_stub_qemu.S i2c_hal.S kpd_hal.S led_hal.S
platform/mt6795/  platform_init.S (board tables) + fb_lk_reuse.S (LK reuse)
platform/qemu/    platform_init.S (board tables, no-MMIO stub)
fs/ user/ tools/ tests/
```

`Makefile` discovers sources with `find $(RUNTIME_DIRS)` including
`gui` and `hal`, then filters per platform so exactly one board table
is linked: MT6795 excludes `platform/qemu/platform_init.S`; QEMU
excludes `platform/mt6795/platform_init.S`, `fb_lk_reuse.S`,
`hal/mmc_hal.S` and `fs/ainafs/ainafs.S` (the `mmcselfelf` target
re-adds `hal/mmc_hal.S` explicitly).

## Memory map (Addendum §1b, post-move sources)

| PA | Role | Size / end | Notes |
|---|---|---|---|
| `0x40080000` | Kernel load/entry (`boot/linker.ld`) | image + BSS, ends well before `0x46000000` | LK/QEMU `-kernel` entry |
| `0x46000000` | Stage-2 cache scratch | ≤1 MiB staged payload | **Dead code**: `load_stage2_from_cache` has no caller |
| `0x46200000` | Stage-2 load destination | ≤1 MiB, ends ~`0x46300000` | Shell `do_stage2` loads+prints here, never branches |
| `0x50000000` | User slabs (`hal/mmu_hal.S` `USER_PA_BASE`) | 8 × 2 MiB, ends `0x51000000` | Per-task EL0 slabs |
| `0x51000000` | Big private slabs (`USER_BIG_PA`) | ≤16 MiB/task; all-max would reach `0x58000000` | Capped per mapping; see overlap note |
| `0x58000000` | SHM window (`USER_SHM_PA`) | 16 MiB → ends **exactly** `0x59000000` | **Adjacency warning below** |
| `0x59000000` | FB **backbuffer** | `height*stride` (1440×2560 RGBA = 14,745,600 B, ends ~`0x59E10000`) | Board value via `board_mm_init()` |
| `0x5A000000` | Kernel buddy/slab arena | 96 MiB → ends `0x60000000`; three 32 MiB buddy roots | Starts after the fixed framebuffer; QEMU 512 MiB RAM ceiling |

User VA windows (no PA overlap): slab `0x4000000000`, FB
`0x4010000000`, big `0x4020000000`, SHM `0x4030000000` (`hal/mmu_hal.S`).

**SHM/backbuffer adjacency (critical):** a fully mapped SHM window
occupies `0x58000000..0x59000000`, ending exactly where the backbuffer
begins — no guard page. Phase 2 therefore requires
`board_mm_init()` (both board files) to publish
`g_board_shm_base/g_board_shm_size/g_board_backbuffer_base/
g_board_backbuffer_size` and **park forever if SHM end > backbuffer
start** instead of aliasing silently. The backbuffer is reached
through the static identity map (`hal/mmu_hal.S`: VA
`0x40000000..0x7FFFFFFF` Normal WB, L1 index 1), not a dedicated
mapping — a board with a different DRAM base must re-derive the whole
layout (slabs, SHM, backbuffer, identity window) together.

## LK reuse is not a display driver

- `fb_lk_probe` (`platform/mt6795/fb_lk_reuse.S`, MT6795 only) only
  **reads** LK leftovers: DISP_OVL0 registers at `0x1400C000`
  (EN/SRC_SIZE/PITCH/L0_ADDR) and the DTB `/chosen`
  `atag,videolfb*` properties. It publishes `g_fb_*` in the bridge and
  draws a test pattern. Zero panel/DSI programming.
- `fb_hw_trigger` only **pulses** MUTEX0_EN / OVL_TRIG / DSI START+CMDQ
  on hardware LK already initialised. Bridge `fb_flush` calls it only
  under `PLATFORM_MT6795` (after the D-cache clean). Not panel init.
- Bridge (`gui/bridge/fb_hw_bridge.S`) owns geometry + primitives +
  flush for both boards. QEMU has no LK/OVL0: tests publish a fake
  framebuffer with `fb_set_mode` (shell `ui <addr>`) into the same
  `g_fb_*` globals. Do not write a real panel driver into either file.

## Board tables: `board_mm_init()` / `board_irq_init()`

Defined once per build in `platform/<board>/platform_init.S`
(globals in `.bss`, published by the hooks):

| Global / hook | MT6795 | QEMU virt |
|---|---|---|
| `g_board_uart_intid` | **123** (UART0 SPI 91 + 32, stock DTB `AP_UART0`) | **33** (PL011 SPI 1 + 32) |
| `g_board_timer_ppi` | 30 (architectural) | 30 |
| `g_board_shm_base/size` | `0x58000000` / 16 MiB | `0x58000000` / 16 MiB |
| `g_board_backbuffer_base/size` | `0x59000000` / 14,745,600 | `0x59000000` / 14,745,600 |
| `board_irq_init()` → `x0` | stores 123/30, returns 123 | stores 33/30, returns 33 |
| `platform_init()` | `board_mm_init` + `board_irq_init` + `fb_lk_probe` + `fb_ui_render` | `board_mm_init` + `board_irq_init` only (no MMIO; fake FB preserved) |

Call sites in `boot/start.S`:

1. `bl board_irq_init` right after `gic_init`, **before** `timer_init`
   — `hal/timer_hal.S` routes `g_board_timer_ppi` (no `#30` literal) and
   `kernel/irq/irq.S` dispatches against the same global (mirrors the
   UART `g_uart_irq` pattern; `0` still means "RX disabled").
2. `bl platform_init` unconditionally (expdb init stays MT6795-only).
3. Shell path: `bl board_irq_init; bl uart_rx_init`, except
   `SHELL_POLLED` which still passes the `0` disabled sentinel.

Preserved: the EL3-entry `GICD_IGROUPR0` write setting PPI 30 → Group 1
(`boot/start.S` EL3 block) runs only when entered at EL3. On the phone
LK hands over at EL1 with PPI 30 already grouped by LK — that LK
dependency is unchanged and must be noted by any new board whose
firmware enters at EL1.

## GUI HAL boundary

`gui/logic/fb_ui_logic.S` is a HAL client. It may call only:

- Bridge: `gui_fb_init` (= `fb_info`: base/width/height/stride),
  `gui_fb_set_base`, `gui_fb_flush`, `gui_fb_draw_rect`,
  `gui_fb_draw_rect_outline`, `gui_fb_clear`, `gui_fb_draw_text`,
  `gui_fb_draw_char/hex/dec` (wrappers in `fb_hw_bridge.S` /
  `fb_font_hal.S` symbols).
- Itself: `gui_fb_draw_icon` / `gui_fb_draw_icon_scaled` (icon raster,
  formerly `fb_draw_icon*`), `gui_set_screen/drawer/focus`, `gui_tap`
  (aliases of `ui_set_*`/`ui_tap`), and its own render entry
  `fb_ui_render` (kept for shell/syscall/platform callers).

It must never touch OVL0/DSI/MUTEX MMIO and never use the geometry
immediates `1440/2560/5760/5648/0x59000000`. Full-width bars and the
icon snapshot compute from cached `fb_info` (`g_ui_fb_width/height/
stride`, set at render entry):

- stride is `width*4` (5760 at 1440); icon `row_advance = stride − 28*4`
  (the old `5648` literal), pixel offset `(y*width + x)*4` (the old
  `#1440` literal);
- the blit is one linear `height*stride` copy backbuffer → frontbuffer
  and asserts front stride == cached backbuffer stride (mismatch skips
  the copy instead of tearing).

Tile-grid layout constants (margins/pitches/colors) are unchanged, so
the dashboard at 1440×2560 is pixel-identical.

## Stage-2 dead code (do not resurrect)

`load_stage2_from_cache` (`boot/stage1_loader.S`) has no caller and
boot never branches to stage 2. The shell `do_stage2` loads to
`0x46200000`, prints the entry point and returns. `boot/stage2.S`
(incl. its QEMU PL011 `0x09000000` hardcode) is preserved as-is.
Moving these files is fine; wiring them into boot is a separate,
deliberate change.

## Build & test

```sh
make clean && mkdir -p build
make test                                   # PLATFORM=qemu (default)
make PLATFORM=mt6795 test
make PLATFORM=mt6795 build                  # link check for the phone image
```

`tests/unit/test_fb.sh` / `test_gui.sh` compute peek addresses as
`FB_BASE + y*(width*4) + x*4`; `test_uart.sh` checks the MT6795
`board_irq_init` disassembly for `#0x7b` (123),
`g_board_uart_intid` in `nm`, and `bl board_irq_init` in `boot/start.S`
(no `mov x0, #123/#33` ladder). Boot banner strings are unchanged.

## How to add a new board

1. Create `platform/<name>/platform_init.S` defining the three hooks
   and six globals above (copy the QEMU stub, change values). Cite
   each value's source in a comment (DTB node/SPI, architectural PPI,
   DRAM layout) — store post-+32 INTIDs, not SPI numbers.
2. Add the file to the `Makefile` platform filters so exactly one
   board file links per `PLATFORM=` value, and check the flag block:
   today any non-`qemu` platform gets `-DUART_MT6795 -DPLATFORM_MT6795`
   (`fb_flush`'s trigger guard keys off `PLATFORM_MT6795`), so a new
   board needs its own define/filter review.
3. If the board has LK-style handoff FB leftovers, add a reuse file
   like `fb_lk_reuse.S`; if it has real display hardware, it needs a
   real driver — do not pretend reuse is one. QEMU-style boards keep
   the `fb_set_mode` fake path (no MMIO in `platform_init`).
4. Re-derive the whole RAM layout for `board_mm_init()` and keep the
   SHM-end ≤ backbuffer-start guard; update the table above.
5. Add static checks mirroring `test_uart.sh` (hook symbol, INTID
   immediate, no literal ladder in `boot/start.S`) and run both
   `make test` and `make PLATFORM=mt6795 test`.
6. Hardware-verify (boot log + GUI at native panel size) before
   closing the board's tickets. **Never flash `preloader`**; generated
   `.img` files are artifacts, never commit them or NVRAM/IMEI/modem
   blobs, and keep the `blu-xl` submodule clean.
