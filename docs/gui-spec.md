# AINAOS GUI & Action Harness Specification

**Status:** Active specification (tracked in GitHub issue `#117`; UI toolkit in
`#56`). **Visual identity: Windows Phone 7 Metro** per owner direction in
`#125` (tranches 1–2 landed) — this supersedes the original "Slab-Metro"
fusion (Windows Phone Metro × Lumen OS 2 Slab UI) for all rendered surfaces.
The Slab-Metro name survives only in historical code identifiers/comments;
the Harness/capability contract (§5) is unchanged. On-device verification of
every surface at `1440×2560` remains tracked under `#137`.

**Implementation status key:** ✅ implemented and QEMU-tested ·
🚧 partial/stub · 📋 planned (not yet implemented — do not read as current).

---

## 1. Purpose

AINAOS boots on the **BLU Pure XL** (`1440×2560`, MediaTek MT6795), runs an
**on-device LLM daemon in the background**, and presents a touch-first
**GUI + Action Harness** as the primary user shell:

1. **LLM Action Harness (primary surface):** Captures user intent
   (text/touch initially; voice/context later), forwards it over kernel IPC
   to the background LLM daemon, and executes structured actions against
   registered OS and phone capabilities (`sys.info`, `shell.exec`, `ui.*`,
   `disp.brightness`, and device functions such as `Phone`, `Camera`,
   `WiFi`, `Fingerprint`, `Audio`).
2. **Phone Launcher & Device Functions:** Exposes all phone functions
   cleanly in one flat, responsive UI for both direct touch use and
   agent-driven control.

---

## 2. Priority Split: Funding Demo MVP vs Full Build

### Phase A — Funding Demo MVP (Immediate Priority)
All current kernel, display, and model work is directed toward getting this
end-to-end demo running on the BLU Pure XL ASAP:
1. **Boot on BLU Pure XL** with visible display output (`#16`, `#17`, `#38`
   — reusing LK's `fb_base` first). 🚧 QEMU-complete; device boot under `#137`.
2. **Background LLM daemon** running in EL0 (tiny int8 transformer
   `#67`/`#68`, with `CPACR_EL1.FPEN` + NEON context switching and >2 MB
   user slabs from `#118`). ✅ in QEMU (generation loop + `llm bench`
   harness, `#68`/`#70`).
3. **Metro GUI + Harness shell** (`#56`, `#117`): Lock/Home screen with
   pinned **AINA Harness tile**, **live telemetry tiles**,
   **System/Device tiles** (Phone/Camera/WiFi/Fingerprint registered as
   clean stubs), UART/shell input, and live LLM prompt → action execution
   visible on screen. ✅ in QEMU; on-screen keyboard 📋 (see §4).

### Phase B — Post-Demo Full Hardware & Apps
- Animated transitions, Control Center, PDA
  apps (`#49`), and full device drivers (`Camera`, `Fingerprint fpc1020`,
  `WiFi MT6630`, `Modem/Phone`, `Audio`, `Sensors`) via `morluto/rea`
  reverse engineering (`#119`) and/or Halium-style driver wrapping (`#115`).

---

## 3. Visual Identity: Windows Phone 7 Metro (`#125`)

### 3.1 Core Rules (WP7 design guide, 2010)
1. **Clean, light, open, fast** — ample whitespace, reduced clutter;
   typography is elevated. Our Gucina wordmark stands in for Segoe WP
   (the guide forbids redistributing Segoe; the stand-in is fine).
2. **Content, not chrome** — flat solid surfaces only: **no** gradients,
   **no** blur/glassmorphism, **no** drop shadows, **no** ornament chrome,
   **no** rounded-icon grids or bottom dock. Sharp square corners
   everywhere (supersedes the old `30 px` slab radii).
3. **Integrated hardware/software** — the status bar behaves like a phone
   (carrier/signal/battery cluster, §3.3).
4. **World-class motion** — 📋 future: transitions when touch input lands.
   Current rendering is static double-buffered frames (`#56`); there is
   **no** finger-follow dragging, spring physics, or translucent touch
   circle in the code today.
5. **Soulful and alive** — live tiles: the CORE tile and Harness tile stay
   accent-filled with live values; diagnostic values are the content.
- **Icons:** Custom monochrome line glyphs in `paper` (on accent) or an
  accent colour (on dark cards), drawn at 4× with
  `fb_draw_icon_scaled` — no emoji, no blurring.

### 3.2 Design Tokens
Encoded in code as little-endian RGBA8888 (`0xAABBGGRR`) in
`gui/logic/fb_ui_logic.S`. Logical coordinate system `390×844` scaled to
physical `1440×2560` (`S ≈ 3.69` on BLU Pure XL, 1440×2560 in QEMU tests):

| Token | Hex | Role |
|---|---|---|
| `ink` | `#141414` | Primary dark canvas/background, text on accent tiles |
| `card` | `#1E1E1E` | Metro dark card fill (telemetry tiles, drawer cards, workspace) |
| `paper` | `#F3F0E8` | Warm off-white text on `ink`/`card`, glyphs on accent tiles |
| `muted` | `#C9C5BC` | Secondary metadata, telemetry labels, timestamps on `ink`/`card` |
| `orange` | `#FF6A2B` | Primary WP7 accent: live tiles (Harness/Core/Phone/…), lock pill, accent bars |
| `lilac` | `#C8B8FF` | CAPTURE accent: drawer accent bar, Photos icon, chip label |
| `lime` | `#DFFF5E` | TOOLS accent: drawer accent bar, eMMC icon, focus border, chip label |
| `sky` | `#7FD4FF` | IRQ icon accent, chip label |

- **Typography:** Segoe UI alpha atlases pre-rendered on the host
  (`tools/gen_font_segoe.py` → `gui/bridge/fb_segoe_hal.S`), blended
  per-pixel by `gui/bridge/fb_font_hal.S` (the old scaled 8×8 bitmap
  font is retired; advances/layout are unchanged):
  - Classic API (`fb_draw_char` family): **Segoe UI Regular** exact-size
    atlases at cells 8/16/24/32/48/128 (scales 1/2/3/4/6/16; other
    scales resample from Regular 128).
  - AA API (`fb_draw_char_aa`, HOME): **Segoe UI Light** at
    16/24/32/48; **Bold 128** for sizes ≥ 64 (hero calendar numeral).
  - Giant lock numerals (hour/minute): scale 22 via Regular resample.
  - Tile values: Regular scale 2 (`ui_kv_*_p` paper variants on dark
    cards, `ui_kv_*` ink variants on accent).
  - Metro convention: crisp uppercase labels for telemetry tiles.
  - The baked dashboard wordmark remains the separate Gucina bitmap
    (`fb_draw_wordmark`, unchanged).

### 3.3 Implemented HOME dashboard (WP7 start screen, `#123`–`#125`)

The kernel-side dashboard (`gui/logic/fb_ui_logic.S`, `fb_ui_render`) is a
WP7 start screen: a 6-column × 10-row grid of flat tiles on `ink`, no
chrome and no hero. ✅ QEMU-verified by `tests/unit/test_fb.sh` +
`tests/unit/test_gui.sh` pixel peeks.

- **Grid metrics (physical 1440×2560):** 10 px outer margin, 8 px gutters,
  238 px column pitch, 240 px row pitch; tiles start at `(10,100)`, so
  `x(col) = 10 + 238·col`, `y(row) = 100 + 240·row`, `w(n) = 238n − 8`,
  `h(n) = 240n − 8`.
- **Status strip (y = 0…84):** `ainaos v0.1` at left; right side carries a
  phone-style status cluster — crossed-out signal bars for SIM1/SIM2 with
  carrier labels, crossed-out WiFi, and an unfilled battery outline. These
  are declarative placeholders (no modem/charger driver yet, `#124`).
- **Accent live tiles (`orange`, PAPER glyph + label):** Harness (4×2),
  Core (2×2), Phone / Camera / Photos (2×2 each).
- **Telemetry tiles (`card #1E1E1E`, PAPER values, MUTED labels, one accent
  line icon each — sky / lilac / lime):** IRQ, Memory, eMMC (2×2 each).
- **Console tile (4×2, `card`):** `CONSOLE / BOOT LOG` header plus the
  newest 10 ring-buffer rows at scale 2; tapping enters the full console
  screen (§4.5).
- **System tile (2×4 tall, `card`):** uptime (s), timer frequency, IRQ and
  tick counters, task count and the memory/framebuffer summary.
- **Shell / Settings tiles (2×2, `card`):** terminal and slider glyphs.
- **Drawers (CAPTURE / TOOLS / SYSTEM):** opening a drawer replaces the
  grid below the Harness tile with two dark capability cards (12 px accent
  left bar — lilac/lime/paper; PAPER name, MUTED description, paper
  `CALLS` counter) plus a full-width last-capability result card.
  There is **no tab bar** (dead `ui_tab_*` strings removed in tranche 2);
  instead a **WP7 pivot header row** (`#125` tranche 3, band `y 92..252`
  above a grid re-origined to `y=252`, row pitch 240→224) shows
  `CORE / CAPTURE / TOOLS / SYSTEM` pivot titles (scale 6; active = PAPER
  with a 6 px accent underline — orange/lilac/lime/paper — inactive =
  MUTED). Tapping a pivot title toggles the matching drawer (hit id 7,
  same as the tile taps); the tile taps remain as a second affordance.
  ✅ QEMU-verified by `tests/unit/test_fb.sh` pivot peeks.

---

### 3.4 START — clean-blue HOME screen (`#138`, under `#125`)

Screen 5 is the user-facing HOME screen (`screen start`); screen 0 keeps
its name `home` in the shell for compatibility and is now the
**Diagnostics** surface, rendering unchanged from §3.3. Full spec:
`docs/home-screen.md`. ✅ QEMU-verified by `tests/unit/test_touch_home.sh`
(canvas/tile pixel peeks, tap ids 10–24, keypad focus, LONG return to
Diagnostics).

- Cool-white canvas (`#F7FAFD`), blue live tiles (`#0078D4`: AINA 4×2,
  Phone, Messages, People), white cards with hairline borders for the
  remaining apps, blue-deep focus outline. Same grid metrics as §3.3.
- No debug content: no console/telemetry/build string; the AINA tile
  shows only the live assistant action or "Ask me anything".
- Entry/exit: `screen start` / `screen diagnostics` shell aliases,
  status-strip long-press (`ui_status_long_press`), keypad NEXT/PREV/
  SELECT/LONG on screen 5. (Boot default superseded by Lumen HOME, §3.5.)

---

### 3.5 LUMEN HOME — boot-default user screen (Phase 3, screen 6)

Screen 6 (`gui/logic/home_screen.S` + `gui/logic/tab_bar.S`) is the
boot-default HOME screen, superseding §3.4 as the user surface (screen 5
START remains reachable via `screen start`). Black canvas, translucent
Lumen tab bar (`Home|Apps|People|Settings`, accent `#00A0DC` underline,
static clock + battery), rounded gradient Metro tiles (radius 8,
`#00A0DC`→`#008AC0`, AA labels/icons; Calendar "22" and Quotes are the
live tiles), and a bottom nav bar (Back / Windows / Search). Tile taps
show a pressed state (20% darken) and return hit ids 30+; tab taps 25–28;
nav taps 50–52. Only the Home tab renders tiles in v0.1 — the others show
a "Coming soon" empty state. Geometry derives from `fb_info`
(`g_fb_width`/`g_fb_height`): tile width `(W-96)/3` per spec; row heights
fit 7 row-units to the available height so all 15 tiles are on-screen at
1440×2560. Entry/exit: `screen home`, Windows nav, Back nav or keypad
LONG or shell `harness` → Diagnostics (screen 0, unchanged). Renderer
primitives: `fb_draw_rounded_rect`, `fb_draw_gradient`,
`fb_draw_gradient_rounded`, `fb_draw_text_aa`, `fb_blend`/`fb_blend_fill`
(`gui/bridge/fb_hw_bridge.S`, `gui/bridge/fb_font_hal.S`). ✅ QEMU-verified
by `tests/unit/test_lumen_home.sh`.

---

## 4. Screen Layout

Screens are selected by `g_ui_screen` (`0=HOME`/Diagnostics, `1=LOCK`,
`2=HARNESS`, `3=CONSOLE`, `4=DEMO` — the `#56` toolkit example,
`docs/toolkit.md` — `5=START` HOME, `#138` — `6=LUMEN` HOME boot default,
Phase 3 — `7=NOTES`, `8=CALCULATOR`, `9=FILES` PDA apps, `#49`),
driven from the shell (`screen home|start|diagnostics|lock|harness|console|demo|notes|calc|files`,
`drawer core|capture|tools|system`) and by tile taps. All geometry is
1440×2560-derived; touch mapping (`ui_hit_test`) uses the same tile
constants, so colour-only changes cannot break input.

1. **Boot Splash** 🚧 — static image from the `logo` partition
   (`tools/make_logo.py`, splash v4 with the red handwritten
   "just ^" tagline correction; v3 lineage in `#121`), pure-black charge
   frames in charge mode (`#122`). The originally-specified animated
   colour-band slide-in is **not implemented** and is dropped from the
   target: WP7 has no such splash. On-device photo verification of v4
   pending under `#137`.
2. **Lock Screen** ✅ (Metro, `#125` tranche 2) — flat `ink` ground, no
   bands: `ainaos v0.1` top-left (PAPER), giant hour (`12`) and minute
   (`09`) numerals at scale 22, MUTED `AINA: READY` live line, date at
   scale 5, up to two MUTED notification lines, and one orange
   `"PUSH THIS SLAB UP TO OPEN"` pill (INK text) as the only accent.
   Tapping unlocks to HOME. (Numerals/date are still declarative
   placeholders; a clock source now exists — the `#49` shell `clock`
   wall clock — but the lock numerals are not wired to it yet.)
3. **Home Screen** ✅ — WP7 start-screen tile grid (§3.3). The Harness
   tile shows live prompt/reply + tok/s when the LLM SHM is live,
   otherwise the static readiness text; tapping it opens the
   **Harness Workspace**:
   - Dark title bar (`card` + 12 px orange accent bar), dark Action
     Execution Card (PROMPT label MUTED, prompt/reply/last-capability
     PAPER, read from the daemon SHM mailbox at `0x58000000`).
   - Four quick-action chips (STATUS / CAM / WIFI / PHONE): dark cards
     with accent-coloured labels (lime / lilac / sky / orange), tapping
     dispatches the matching capability.
   - Input today is UART/shell (`llm <prompt>`, `llm bench [n]`,
     `llm load <path>`) plus injected tap/keypad/touch test commands. 📋 On-screen Slab keyboard
     with key-flash press feedback is **not implemented** (the touch
     driver `#45` has landed; the keyboard itself is future work);
     token-level streaming to the GUI is likewise future
     work — the daemon generation loop itself exists (`#68`).
4. **Drawer screens** ✅ (CAPTURE/TOOLS/SYSTEM, `#125` tranches 2–3) — dark
   capability cards as in §3.3, opened from the WP7 pivot header row
   (tranche 3) or the Camera/Photos/Shell/Settings tiles. Current card
   pairings: CAPTURE → `CAM.OPEN`/`AUDIO.BEEP`, TOOLS → `SYS.INFO`/`AUDIO.BEEP`,
   SYSTEM → `TEL.IDLE`/`NET.STAT`; tapping a card invokes the capability
   through the registry (§5) and shows the result strip.
5. **Console Screen** ✅ — full-screen boot/UART log (screen 3), entered
   from the Console tile or long-press; SGR colours map to the token
   palette.
6. **PDA Apps: Notes / Calculator / Files** ✅ (`#49`) —
   kernel-side screens 7/8/9 in the Metro style: Notes (4 slots × 32 B,
   shell `note <slot> <text>` sets, tap-to-focus bands, hit 20+slot),
   Calculator (tap keypad `C / * − 7 8 9 + 4 5 6 = 1 2 3 0`, signed
   display + pending-op glyph, div-by-zero→0), Files (GPT partition
   rows from the boot-parsed globals, placeholder card when no valid
   GPT). State is peekable globals (`g_notes_buf`, `g_calc_*`,
   `g_files_count`); QEMU-verified by `tests/unit/test_pda.sh`.
   Physical touch operation hardware-verified 2026-12-14 (#45/#137).
   Clock (screen 10, added 2026-12-15): big local time from
   `clock_now_sod()`, TZ± / ALARM± / ARM tap buttons (hits 50–54);
   lock-screen numerals now also live from the same source. Notes
   slots persist to a CRC-checked block at expdb partition block 0
   (save on `note`, load at shell bring-up; cross-reboot persistence
   is hardware-verified on next flash — the QEMU stub disk is
   reformatted per boot). Settings (screen 11, added 2026-12-15):
   BRIGHTNESS−/+ drive `pwm_set_level` (duty + EN + commit, stock
   `ddp_pwm` order); VOLUME−/+ adjust the persisted level (applied
   once the audio driver lands — the screen says so). Brightness
   blanking on hardware is still under diagnosis (`PWMDUTY` log).
7. **Pull-Down Control Center** 📋 — **not implemented**. Remains a
   Phase-B target (quick toggles, brightness/volume slabs, LLM daemon
   status slab) pending the panel/brightness driver path (touch input
   landed with `#45`); it must follow the WP7 rules above when built.

---

## 5. Kernel & Harness Interface Requirements

To ensure current kernel work supports both the demo and future hardware
(`#118`): status of each item is marked honestly.

- **FP/SIMD (NEON):** ✅ `CPACR_EL1.FPEN` enabled at boot + `q0–q31`/
  `fpsr`/`fpcr` saved in TCB on task switch (LLM daemon runs NEON EL0).
- **Large Memory Slabs:** ✅ per-task `TTBR0` mapping >2 MB (daemon state
  slab 4 MB, SHM window 8 MB of the 16 MB kernel cap).
- **Syscalls (`svc #0`):**
  - ✅ `SYS_SHM_MAP` — daemon ↔ GUI/shell mailbox (PA `0x58000000`;
    prompt/reply/tok-s fields, bench + generation fields per `#68`/`#70`).
  - ✅ Framebuffer access via the `gui_fb_*` bridge (`fb_info` geometry,
    double-buffered `fb_ui_render` + blit) for kernel-side screens.
    EL0 apps draw through `SYS_FB_INFO` (9, maps the FB into the task's
    user window) + `SYS_FB_FLUSH` (10, cache clean + scanout trigger),
    wrapped by `aina_fb_info`/`aina_fb_flush` in `user/lib/libaina.S`
    and proven end-to-end by `user/el0test.S` (`#56`); on QEMU the fake
    FB mode is published at boot by `platform_init`. Windowed apps
    (`kernel/win.S`, `#56`) draw into an offscreen surface mapped by
    `SYS_FB_INFO` and composite on `SYS_FB_FLUSH`; `SYS_TOUCH_READ`
    (35) delivers routed taps (`user/appdemo.S`, `test_appdemo.sh`).
  - 🚧 `input_read` unified touch/key/UART queue — partially landed:
    physical touch feeds the shell hit-test paths (`#45`, hardware-
    verified), and windowed EL0 apps read routed taps via
    `SYS_TOUCH_READ` (35, `#56`); a single unified input queue for
    shell + EL0 remains future work.
- **Capability Registry:** ✅ `kernel/cap.S` — every device function
  (including `Phone`, `Camera`, `WiFi`, `Fingerprint`, `Audio`) registers
  a uniform capability descriptor (`LIVE` vs `STUB`, call counter); the
  Harness/LLM shell invokes real drivers as they land and returns clear
  status for post-demo stubs instead of crashing.
- **LLM shell surface:** ✅ `llm <prompt>` (normal ≤8-token continuations,
  EOS stop), `llm bench [n]` (yield-free sustained tok/s, `#70`), and
  `llm load <path>` (weights from AINA-FS into the SHM external window,
  daemon re-validates per request, `#68`) in the EL1 shell; methodology
  and QEMU numbers in `docs/llm-benchmark.md`.
