# AINAOS Phase 1 Audit Report

**Audit Scope** – Phase 1 only (no code changes, no refactoring).  
**Deliverable** – `docs/AUDIT_PHASE1.md` (this file).  
**Next Step** – after approval: “Audit complete. Do you want me to proceed to Phase 2 refactor?”

---

## 1. Repository Overview

| Directory | Key Contents |
|-----------|--------------|
| **drivers** | `fb_ui.S`, `fb_lk.S`, `fb_font.S`, `fb_wordmark_data.S`, `mmc_mtk.S`, `uart.S`, `gic.S`, `timer.S`, `led.S`, `kpd_mtk.S`, `i2c_mtk.S` |
| **boot** | `start.S`, `stage1_loader.S`, `stage2.S`, `vectors.S`, `panic.S`, `linker.ld` |
| **kernel** | `mm/mmu.S`, `sched/sched.S`, `syscall.S`, `irq/irq.S` |
| **fs** | user‑space file‑system related `.S` files |
| **user** | application‑level code, flat‑land linker script (`flat.ld`) |
| **platform** | `mt6795/init.S`, other SoC init files |
| **Makefile** | Build configuration, platform‑specific flags (`UART_MT6795`, `PLATFORM`) |
| **docs** | `gui-spec.md`, `hardware/boot-logo.md`, `AUDIT_PHASE1.md` (new) |
| **tests** | `unit/test_fb.sh`, `unit/test_gui.sh` |
| **tools** | logo generation scripts (`make_logo.py`, `make_logo_charge.py`) |

---

## 2. Hardware Assumptions Table  

| File | Line(s) | Hardware / Platform Specific Element | Used By | Portability Impact |
|------|----------|------------------------------------|---------|--------------------|
| `drivers/fb_lk.S` | 17‑19 | Default screen size **1440 × 2560**, stride **5760** (RGBA8888) | `fb_lk_probe`, `fb_ui_render`, tile geometry calculations | Changing resolution or pixel format requires recalculating tile coordinates, backbuffer stride, and UI layout. |
| `drivers/fb_lk.S` | 510 | Stride **5648** (1440 × 4 + margin) used for off‑screen backbuffer composition | `fb_ui_render`, `ui_blit_backbuf` | Any deviation from the assumed stride breaks tear‑free composition. |
| `drivers/fb_lk.S` | 1034 | Backbuffer physical address **0x59000000** (swap‑in location) | `ui_blit_backbuf`, `fb_ui_render` | Memory layout changes (e.g., different DRAM layout) must be reflected here. |
| `drivers/mmc_mtk.S` | 216 | MSDC0 base address **0x11230000**, register size **0x10000** | `mmc_init`, `mmc_topckgen_hclk`, all eMMC operations | Different SoC may use a different base address or register layout; driver must be retargeted. |
| `drivers/mmc_mtk.S` | 1205‑1207 | TOPCKGEN CLK_CFG_3 (clock gating for MSDC) | `mmc_topckgen_hclk` | Clock‑framework differences (e.g., CLK_TREE) may require new register definitions. |
| `drivers/uart.S` | 285 | UART0 base **0x11002000** (MT6795) – registers differ from PL011 (**0x09000000**) | `uart_put`, `uart_getc`, `uart_puts` | Porting to a PL011‑based UART requires register‑level changes and possibly a different interrupt ID. |
| `drivers/gic.S` | 109 | GICD_IGROUPR0: PPI 30 → **Group 1** configuration | `boot/start.S` (timer init) | Other platforms may group PPI 30 differently or use a separate GICC. |
| `drivers/timer.S` | 11 | Physical timer interrupt **PPI 30** (used for `timer_init`, `timer_tick`) | `timer_init`, `timer_tick`, `timer_tick_test` | If the platform does not expose a PPI 30 timer, the timer driver must be re‑wired. |
| `boot/linker.ld` | 12 | Load address **0x40080000** for kernel entry | `stage1_loader`, `boot` entry point | Changing the load address breaks the stage‑2 loader expectations and vector table layout. |
| `kernel/mm/mmu.S` | 10‑12 | Identity map of **first 1 GiB** (0x40000000 – 0xFFFFFFFF) | MMU initialization in `boot/start.S` | Platforms with a different physical memory map need new MAIR/TCR settings. |
| `platform/mt6795/init.S` | 6 | Calls `fb_lk_probe` and `fb_ui_render` – hardware‑specific display init | `fb_lk_probe`, `fb_ui_render` | Other SoCs may need different probe sequences or omit the FB probe entirely. |
| `Makefile` | 15‑17 | Platform selection (`PLATFORM=qemu` vs `PLATFORM=mt6795`), UART flags (`UART_QEMU`, `UART_MT6795`) | All builds | Adding a new platform requires new conditionals and possibly new linker scripts. |

*Only the most critical hardware‑specific lines are listed; many other files contain similar hard‑coded values.*

---

## 3. GUI Architecture – 3‑Layer Breakdown  

| Layer | Responsibility | Representative Files | Functions that would call the proposed HAL |
|-------|----------------|----------------------|-------------------------------------------|
| **Logic Layer** | High‑level UI logic: tile grid layout, status bar, drawer handling, tap/focus dispatch, backbuffer composition. | `drivers/fb_ui.S` | `ui_tap`, `ui_set_screen`, `ui_set_drawer`, `ui_set_focus`, `fb_ui_render`, `fb_draw_icon_scaled`, `fb_draw_text` |
| **Bridge Layer** | Low‑level framebuffer operations, icon/text rendering, hardware register access (OVL0, DSI0, MM_MUTEX), backbuffer swap. | `drivers/fb_lk.S`, `drivers/fb_font.S`, `drivers/fb_wordmark_data.S` | `fb_lk_probe`, `fb_hw_trigger`, `fb_draw_icon`, `fb_draw_text`, `fb_draw_wordmark`, `fb_flush` |
| **Driver Layer** | Direct hardware register access, clock management, interrupt handling, memory mapping (eMMC, UART, GIC, Timer, Keypad, I2C, LED). | `drivers/mmc_mtk.S`, `drivers/uart.S`, `drivers/gic.S`, `drivers/timer.S`, `drivers/kpd_mtk.S`, `drivers/i2c_mtk.S`, `drivers/led.S` | `uart_put`, `uart_getc`, `gic_init`, `timer_init`, `mmc_init`, `kpd_inject`, `i2c_xfer`, `led_write` |

### Proposed HAL (`gui_fb_*`) Interface

| HAL Function | Purpose | Current Callers (to be migrated) |
|--------------|---------|-----------------------------------|
| `gui_fb_init()` | Probe display, set mode, initialise backbuffer, configure hardware registers. | `fb_lk_probe` (via `fb_ui_render`) |
| `gui_fb_flush()` | Copy backbuffer to frontbuffer, issue FB_FLUSH syscall. | `fb_ui_render`, `ui_blit_backbuf` |
| `gui_fb_draw_icon(id, x, y, scale)` | Scaled bitmap draw (uses `fb_draw_icon_scaled`). | `fb_draw_icon_scaled`, UI tile rendering |
| `gui_fb_draw_text(x, y, str, fg, bg, scale)` | Text rendering (uses `fb_draw_text`). | `fb_draw_text`, UI label rendering |
| `gui_fb_set_screen(scrn_id)` | Switch active screen buffer (front/back). | `ui_set_screen` |
| `gui_fb_set_drawer(drawer_id)` | Manage overlay drawer (rows 2‑3, cols 0‑3). | `ui_set_drawer` |
| `gui_fb_set_focus(box)` | Set focus rectangle for tap/focus handling. | `ui_set_focus` |
| `gui_fb_tap(x, y)` | Dispatch tap to appropriate UI element (tile, drawer, status). | `ui_tap`, `tap_home`, `tap_drawer_right`, `tap_g` |
| `gui_fb_set_status(...)` | Update status‑bar fields (battery, wifi, SIM). | Status‑bar drawing code in `fb_ui.S` |

All current UI code will be refactored to call these HAL functions, isolating hardware specifics.

---

## 4. Coupling Risks (File : Line)

| File / Line | Risk Description |
|-------------|------------------|
| `drivers/fb_ui.S:1034` | Direct access to backbuffer at **0x59000000**; any change to memory layout breaks composition. |
| `drivers/fb_lk.S:17‑19` | Hard‑coded **1440 × 2560** dimensions; tile geometry calculations assume these values. |
| `drivers/fb_lk.S:510` | Hard‑coded stride **5648**; derived from 1440 × 4 + margin. |
| `drivers/fb_ui.S:1497‑1508` | Uses globals `g_fb_stride` and `g_fb_height`; changes require updates in every caller. |
| `drivers/mmc_mtk.S:216` | MSDC0 base **0x11230000** hard‑coded; different SoC may need new base. |
| `drivers/mmc_mtk.S:1205‑1207` | TOPCKGEN CLK_CFG_3 handling; clock‑framework differences may break eMMC init. |
| `drivers/uart.S:285` | UART0 base **0x11002000** (MT6795) vs PL011 (**0x09000000**); register set differs. |
| `drivers/gic.S:109` | GICD_IGROUPR0 for **PPI 30** (Group 1); other platforms may group differently. |
| `drivers/timer.S:11` | Physical timer **PPI 30**; if the platform does not expose this PPI, timer handling fails. |
| `boot/linker.ld:12` | Load address **0x40080000**; stage‑2 loader expects text at **0x46200000** and vectors at **0x40080000**. |
| `kernel/mm/mmu.S:10‑12` | Identity map of first **1 GiB**; other platforms may have different physical layout. |
| `platform/mt6795/init.S:6` | Calls `fb_lk_probe` + `fb_ui_render`; other SoCs may need different init order or omit FB probe. |

These locations are the highest‑risk coupling points; any port to a new hardware platform must address them.

---

## 5. Proposed Target Structure (File‑Move / Split Mapping)

| Current File | Proposed New Location | Rationale |
|--------------|----------------------|-----------|
| `drivers/fb_ui.S` | `gui/logic/fb_ui_logic.S` | Contains UI logic (tile grid, status bar, drawer, tap handling). |
| `drivers/fb_lk.S` | `gui/bridge/fb_hw_bridge.S` | Hardware register access, display probe, backbuffer management. |
| `drivers/fb_font.S` | `gui/bridge/fb_font_hal.S` | Text rendering abstraction. |
| `drivers/fb_wordmark_data.S` | `gui/bridge/fb_wordmark_hal.S` | Wordmark bitmap handling. |
| `drivers/mmc_mtk.S` | `storage/mmc_hal.S` | eMMC driver – may be abstracted for other storage back‑ends. |
| `drivers/uart.S` | `comm/uart_hal.S` | UART abstraction (PL011 vs 16550). |
| `drivers/gic.S` | `interrupts/gic_hal.S` | GIC initialization & routing. |
| `drivers/timer.S` | `timers/timer_hal.S` | Timer services (PPI 30). |
| `drivers/kpd_mtk.S` | `input/kpd_hal.S` | Keypad handling. |
| `drivers/i2c_mtk.S` | `interfaces/i2c_hal.S` | I2C bus access. |
| `drivers/led.S` | `output/led_hal.S` | LED control (currently unused). |
| `boot/start.S` | `boot/start_hal.S` | Entry point, MMU, GIC, timer init – split into generic startup + platform‑specific hooks. |
| `kernel/mm/mmu.S` | `kernel/mm/mmu_hal.S` | MMU setup – platform‑specific MAIR/TCR tweaks. |
| `platform/mt6795/init.S` | `platform/mt6795/platform_init.S` (or merged into `boot/start_hal.S`) | Platform‑specific init; currently only FB probe + UI render. |
| `Makefile` | unchanged (add `GUI_HAL` subdirectory targets) | Ensure build system compiles new HAL files with appropriate flags. |

The split isolates hardware‑specific code, enabling a generic `gui_fb_*` HAL that can be implemented for any SoC (e.g., MT6795 → PL011, different display controller).

---

## 6. Ranked Hardest‑to‑Port List

1. **Display & Framebuffer Layout** – Hard‑coded 1440 × 2560, stride 5760, backbuffer at 0x59000000, tile geometry. Changing resolution or pixel format touches many files (`fb_lk.S`, `fb_ui.S`, UI tile calculations).  
2. **eMMC/MSDC0 Driver** – Register map, clock gating (TOPCKGEN), DMA, error handling are tightly coupled to MT6795 silicon. Porting to a different eMMC controller would require new register definitions and possibly a new driver framework.  
3. **Interrupt & Timer Infrastructure** – PPI 30 timer, GICD grouping, UART interrupt IDs (123/33) are hard‑coded. Other platforms may use different PPI numbers or interrupt controllers.  
4. **Memory Map & MMU Setup** – Identity map of first 1 GiB, load address `0x40080000`, stage‑2 loader scratch area `0x46000000`. Any deviation breaks boot flow.  
5. **Build System & Platform Flags** – Makefile conditionals (`UART_MT6795`, `PLATFORM`) embed hardware assumptions; adding a new platform needs careful flag management and possibly new linker scripts.

---

## 7. Phase 2 Checklist (to be executed after audit approval)

- [ ] Create `gui/` directory hierarchy (`logic`, `bridge`, `hal`).  
- [ ] Implement `gui_fb_*` HAL functions (`init`, `flush`, `draw_icon`, `draw_text`, `set_screen`, `set_drawer`, `set_focus`, `tap`).  
- [ ] Move `fb_ui.S` logic to `gui/logic/fb_ui_logic.S`; replace direct hardware accesses with HAL calls.  
- [ ] Refactor `fb_lk.S` into `gui/bridge/fb_hw_bridge.S`; introduce `gui_fb_init` and `gui_fb_flush`.  
- [ ] Abstract UART, GIC, Timer, MMU, eMMC, I2C, Keypad, LED into HAL modules under `hal/`.  
- [ ] Update `Makefile` to compile new HAL files with appropriate flags; add `GUI_HAL` build target.  
- [ ] Adjust `boot/start.S` to call generic startup then platform‑specific `platform_init` (e.g., `gui_fb_init`).  
- [ ] Update `drivers/fb_ui.S` tap/focus handling to use new UI layer APIs.  
- [ ] Run `make test` and `make PLATFORM=mt6795 test` to verify no regressions.  
- [ ] Perform on‑device verification of tile‑grid dashboard and charge screen (photos) after flashing AINAOS.  
- [ ] Close audit issues #120‑#125 with evidence and update documentation.  

---

*End of audit report.*

Audit complete. Do you want me to proceed to Phase 2 refactor?