# AINAOS HOME screen - clean-blue Metro specification (#138)

**Status: implemented (QEMU-verified) in `gui/logic/fb_ui_logic.S` as
screen 5 (`screen start`); boot default remains Diagnostics (screen 0)
pending touch `#45` on device. See §7.4 test notes.**
This document specifies the user-facing HOME screen. The existing
dashboard (today's screen 0) becomes the **Diagnostics** surface and must
remain byte-identical in look and behaviour, as described below.

Related documents: `docs/gui-spec.md` (design tokens, screen model, harness),
`docs/toolkit.md` (programming surface), `docs/hardware/boot-logo.md`
(splash / charge UI).

---

## 1. Intent

AINAOS currently boots into a diagnostics dashboard: orange accent tiles on
ink, a live console tile, telemetry (IRQ / Memory / eMMC), and Shell /
Settings / System tiles. That is the right surface while bringing up the
phone, but it is not a phone home screen.

The clean-blue HOME screen is the user-facing start experience:

- **Calm and legible** - light canvas, one blue accent family, large tap
  targets, no debug telemetry.
- **Metro, not a dashboard** - the same WP7 flat-tile grammar (sharp
  corners, flat fills, no gradients/shadows), re-coloured and re-populated
  for apps.
- **Honest about bring-up** - tiles that have no driver yet are still
  tappable and return a clear "not available yet" status through the
  capability registry; the screen never pretends a radio or camera works.

The Diagnostics screen is not deleted or restyled. It remains available as
the engineering surface and keeps its exact current rendering, tile map,
hit-test ids and keypad/console behaviour.

---

## 2. Hard constraints

1. **Diagnostics is frozen.** The screen-0 draw path
   (`fb_ui_render` screen 0), its status strip, Harness/Core/Phone/Camera/
   Photos/IRQ/Memory/eMMC/Console/System/Shell/Settings tiles, drawers, and
   `tap_home` handlers stay **byte-identical**. No refactor may move,
   recolour, resize or reorder any of it. New code is additive (new screen
   branch + new tap entry), not a rewrite of screen 0.
2. **No debug content on HOME.** No boot log, console tile, uptime, timer
   frequency, IRQ/tick counters, task count, memory/framebuffer summary,
   eMMC capacity, `ainaos v0.1` build string, or crossed-out placeholder
   radios. The only live content permitted is the AINA assistant tile
   (prompt/reply/action), which is user-facing.
3. **Assembly runtime only.** Host Python is tooling; HOME is drawn from
   AArch64 assembly through the existing `gui_fb_*` bridge.
4. **No toolkit behaviour changes.** Scheduler, console capture, harness
   capability dispatch, and the existing screen ids 0..4 keep their
   semantics. `screen home` must still select the diagnostics dashboard.
5. **Geometry from `fb_info`.** Physical layout below is given for the BLU
   Pure XL panel (1440x2560); logical layout is 390x844 (S ~ 3.69). Draw
   code must derive width/height from `fb_info`, not hard-code 1440/2560
   beyond the tile-table constants that already do so on screen 0.

---

## 3. Screen model and navigation

### 3.1 Screen ids

Keep the existing ids untouched:

| id | Current name | New role |
|---|---|---|
| 0 | HOME | **Diagnostics** (rendering byte-identical; shell command `home` unchanged) |
| 1 | LOCK | unchanged |
| 2 | HARNESS | unchanged |
| 3 | CONSOLE | unchanged |
| 4 | DEMO | unchanged |
| **5** | - | **START** - the clean-blue HOME screen (new) |

The id is an implementation detail; the user-facing names are **HOME**
(screen 5) and **Diagnostics** (screen 0). Using a new id avoids any
change to existing tests or shell scripts that mean "the dashboard" when
they say `screen home`.

### 3.2 Entry and exit

| From | Gesture / command | To |
|---|---|---|
| START (HOME) | long-press (>= 600 ms) anywhere on the status strip | Diagnostics (screen 0) |
| START (HOME) | shell `screen diagnostics` (new alias for 0) | Diagnostics |
| Diagnostics | long-press (>= 600 ms) on the status strip | START (screen 5) |
| Diagnostics | shell `screen start` (new) | START |
| any non-HOME screen | existing tap-to-return | screen 0 (Diagnostics), unchanged |
| boot | unchanged this round | screen 0 (Diagnostics) |

Rules:

- **Long-press is the only new gesture.** The existing keypad LONG event
  continues to toggle the full-screen console on Diagnostics. The
  status-strip long-press is claimed only on screen 5 and on screen 0 when
  the exit is desired; it must not interfere with tile taps.
- **No timeout.** Diagnostics does not auto-return; HOME does not
  auto-enter Diagnostics.
- **Boot default** stays screen 0 until the owner approves this spec and a
  separate change flips the default (after touch input `#45` lands). Until
  then `screen start` is the preview path; QEMU tests drive it explicitly.
- **Shell compatibility:** `screen home` remains screen 0. The user-facing
  rename is documentation/UI only; no existing script breaks.

### 3.3 Focus / keypad

- NEXT / PREV move focus across HOME tiles in reading order.
- SELECT activates the focused tile.
- LONG on the status strip is the Diagnostics gesture; LONG elsewhere
  keeps the current console-toggle semantics only on Diagnostics.
- Focus is visual only (blue outline) and does not reorder tiles.

---

## 4. Layout

### 4.1 Canvas

- Physical: 1440x2560. Logical: 390x844.
- Canvas fill: `home-bg` (cool white), not ink.
- Outer margin 10 px, gutter 8 px, column pitch 238 px, row pitch 240 px -
  the **same grid metrics as Diagnostics**, so hit-testing and future touch
  calibration are shared.
- Status strip: y = 0..84 px (same band height as screen 0), hairline rule
  at y = 82..84. No accent fill; the strip blends into the canvas.
- Tiles start at y = 100, exactly as screen 0.
- Tile size 2x2 = 468x472 px; a 4x2 tile = 944x472 px.

### 4.2 Tile map (6 columns x 10 rows)

| Block | Position (col,row) | Size | Tile | Style |
|---|---|---|---|---|
| AINA | 0,0 | 4x2 | **AINA** assistant | blue live tile |
| All apps | 4,0 | 2x2 | **All apps** | white card |
| 1 | 0,2 | 2x2 | **Phone** | blue live tile |
| 2 | 2,2 | 2x2 | **Messages** | blue live tile |
| 3 | 4,2 | 2x2 | **People** | blue live tile |
| 4 | 0,4 | 2x2 | **Camera** | white card |
| 5 | 2,4 | 2x2 | **Photos** | white card |
| 6 | 4,4 | 2x2 | **Music** | white card |
| 7 | 0,6 | 2x2 | **Browser** | white card |
| 8 | 2,6 | 2x2 | **Mail** | white card |
| 9 | 4,6 | 2x2 | **Calendar** | white card |
| 10 | 0,8 | 2x2 | **Maps** | white card |
| 11 | 2,8 | 2x2 | **Weather** | white card |
| 12 | 4,8 | 2x2 | **Settings** | white card |

Coordinates follow the existing formulas:

```
x(col) = 10 + 238*col          y(row) = 100 + 240*row
w(n)   = 238*n - 8             h(n)   = 240*n - 8
```

- The AINA tile is the only 4-wide tile and the visual anchor. It carries
  the greeting / last assistant action; if the LLM SHM mailbox is not
  live it shows a static line ("Ask me anything" / "AINA is ready"), never
  token/s or mailbox addresses.
- **All apps** opens a vertical app list (future screen 6; not part of this
  round). Until it exists, it is a capability-status stub.
- No tile is a console, telemetry, shell, system, or diagnostics entry.
- Settings here opens the normal settings capability; it is visually and
  functionally **not** the Diagnostics Settings tile. Diagnostics is
  reached only by the status-strip long-press.

### 4.3 Status strip

Left: small `ainaos` wordmark or blank. Right: clock (`HH:MM`), battery
outline, and signal only when a modem driver reports state. Unavailable
indicators are **hidden**, not crossed out. No carrier labels, no SIM
placeholders, no build string.

The clock is declarative until a clock source exists; render `--:--` or omit
it rather than showing a wrong time.

### 4.4 Empty / first-boot state

If the app table is empty (no capabilities registered), render the AINA tile
plus one white "Set up AINA" card and the normal status strip. Never fall
back to Diagnostics automatically.

---

## 5. Colour

New tokens are little-endian RGBA8888 (`0xAABBGGRR`), the convention used by
`gui/logic/fb_ui_logic.S`. Diagnostics tokens (`COL_INK`, `COL_CARD`,
`COL_ORANGE`, ...) are unchanged and remain in use on screen 0.

| Token | Hex | RGBA word | Role |
|---|---|---|---|
| `COL_HOME_BG` | `#F7FAFD` | `0xFFFDFAF7` | cool-white canvas |
| `COL_HOME_CARD` | `#FFFFFF` | `0xFFFFFFFF` | white app tile |
| `COL_BLUE` | `#0078D4` | `0xFFD47800` | primary accent / live tiles |
| `COL_BLUE_DEEP` | `#005A9E` | `0xFF9E5A00` | pressed state, small text on white |
| `COL_BLUE_SOFT` | `#E6F2FB` | `0xFFFBF2E6` | selected tile / focus fill |
| `COL_HOME_INK` | `#141414` | `0xFF141414` | text on white tiles |
| `COL_HOME_MUTED` | `#5B6B7B` | `0xFF7B6B5B` | secondary labels, status strip |
| `COL_HAIRLINE` | `#D9E4EF` | `0xFFEFE4D9` | 2 px status rule / card border |

Rules:

- **Blue is the only accent.** No orange, lilac, lime or sky on HOME.
- At most six blue tiles visible at once (AINA + Phone + Messages + People,
  plus optional live badges). Everything else is white on cool white with
  a 2 px hairline; this keeps the screen "clean" rather than a wall of
  colour.
- Text on `COL_BLUE` is white (`#FFFFFF`); text on white cards is
  `COL_HOME_INK`; secondary text is `COL_HOME_MUTED` or `COL_BLUE_DEEP`.
- Contrast: white on `#0078D4` is ~4.5:1 (acceptable for the large tile
  labels used here); small text uses `#005A9E` on white (~7.5:1) and
  `#5B6B7B` on white (~5.6:1).
- No gradients, translucency, shadows, or rounded corners. Pressed /
  focused states are flat fills (`COL_BLUE_DEEP`, `COL_BLUE_SOFT`).

---

## 6. Typography and iconography

- One family: the existing Gucina bitmap raster (Segoe WP stand-in).
- AINA title: scale 6. Tile labels: scale 4, uppercase, left-aligned near
  the tile's lower-left. Status strip: scale 3. Secondary lines: scale 3.
- Maximum two text colours per tile (primary + muted); no more than three
  lines on a 2x2 tile.
- Icons: existing monochrome line glyphs (`gui_fb_draw_icon_scaled`, ids
  0..12) in white on blue or `COL_BLUE` on white. Missing glyphs are added
  to the icon table only if they cannot be expressed by an existing id;
  adding a glyph must not alter Diagnostics output.
- No emoji, no photographic thumbnails, no live badge numbers in v1.

---

## 7. Shared GUI toolkit pieces

HOME must be built from the existing bridge/logic layers. The work is
additive:

### 7.1 New tokens and data

- Add the `COL_HOME_*` / `COL_BLUE*` / `COL_HAIRLINE` equates to
  `gui/logic/fb_ui_logic.S` (or a small included token block). Do not
  rename or change existing tokens.
- Add a read-only tile descriptor table in `.rodata`: `x, y, w, h,
  fill_token, icon_id, label_ptr, capability_ptr` per tile. No dynamic
  allocation; the table is the single source of truth for draw and
  hit-test.

### 7.2 Composition helpers (new, non-invasive)

- `ui_tile_app(x, y, w, h, fill, icon_id, icon_col, label, label_col)` -
  flat fill, centred 4x icon, lower-left label. This is a sibling of
  `ui_tile_icon`; do **not** change `ui_tile_icon` (Diagnostics uses it).
- `ui_status_strip_start()` - new strip renderer (wordmark, clock slot,
  battery/signal slots). Do **not** touch the inline screen-0 strip.
- Optional `ui_home_focus_box()` for the keypad outline, drawn only on
  screen 5.

No new framebuffer primitive is required: `gui_fb_clear`,
`gui_fb_draw_rect`, `gui_fb_draw_text`, and `gui_fb_draw_icon_scaled`
cover the design. If a new primitive is ever added, it must be a pure
addition with no change to existing call sites.

### 7.3 State, render and input

- `ui_screen_start` render function + a case in `fb_ui_render` for
  `g_ui_screen == 5`, placed **after** the existing 1..4 comparisons and
  before the screen-0 fallback. The screen-0 block is not edited.
- `ui_tap_start(x, y)` - own hit-test using the same grid formula, returning
  a new id range (e.g. 10..) so existing ids 0..8 are untouched. Dispatch
  to the capability registry / future screens.
- `ui_set_screen(5)` / shell `screen start`; `screen diagnostics` alias for
  0. `screen home` stays 0.
- Keypad: extend the existing NEXT/PREV/SELECT path for screen 5; add the
  status-strip long-press hook without changing the screen-0 LONG console
  toggle.
- `docs/gui-spec.md` and `docs/toolkit.md` get a short "START" section when
  implementation lands (not in this docs-only round).

### 7.4 Tests (when implementation is approved)

- `test_fb.sh`: pixel peeks for the canvas, AINA tile, one blue tile, one
  white card, the status rule, and the absence of debug strings.
- `test_gui.sh`: tap ids for each tile, focus movement, status-strip
  long-press entry/exit.
- `test_shell.sh`: `screen start` / `screen diagnostics` / `screen home`
  selection.
- **Diagnostics golden:** render screen 0 and compare the full 1440x2560
  RGBA framebuffer against a pre-change capture (SHA-256 equality), and
  assert the existing tap ids are unchanged. This is the acceptance gate
  for "byte-identical".

---

## 8. Out of scope (this round)

- Touch driver `#45`, press feedback, and gesture physics.
- The All-apps list screen, app window lifecycle, EL0 drawing.
- Control Center, dark HOME theme, wallpaper, live badge counts.
- Any change to Diagnostics, the console, scheduler, LLM daemon, boot
  default, or the splash/charge images.

---

## 9. Approval checklist

- [x] Layout and tile map accepted (AINA 4x2 + All apps + 12 app tiles).
- [x] Palette accepted (`#0078D4` primary on `#F7FAFD`; white cards).
- [x] Long-press status-strip entry/exit accepted; `screen home` stays
      Diagnostics. (`ui_status_long_press`; keypad LONG on screen 5 also
      exits to Diagnostics — the keypad has no strip coordinate.)
- [ ] Diagnostics byte-identical gate accepted as the implementation
      acceptance test. (Implemented gate so far: pixel peeks for
      Diagnostics ink canvas + orange tile after a HOME round-trip, plus
      the unchanged `test_gui.sh` tap/focus expectations. A full-frame
      SHA-256 golden compare is still outstanding.)
- [ ] Boot default remains Diagnostics until a separate switch is approved.

Implementation landed as screen 5 (`ui_screen_start`, `ui_tile_app`,
`tap_start` ids 10–24) with `tests/unit/test_touch_home.sh` covering the
QEMU pixel/tap/keypad checks. Remaining: touch-driven long-press on
device (`#45`) and the golden-frame compare above.
