# GUI Toolkit (`#56`)

The minimal GUI toolkit is kernel-side, in two layers:

- **Bridge/HAL layer** — `gui/bridge/fb_hw_bridge.S` (+ `fb_font_hal.S`,
  `fb_wordmark_hal.S`): the `gui_fb_*` wrappers are the *only* framebuffer
  entry points GUI logic may use. They own geometry (`fb_info`), clipped
  raster primitives, text, and `fb_flush` (D-cache clean; on MT6795 it also
  pulses the platform trigger). No panel/DSI init lives here.
- **Logic layer** — `gui/logic/fb_ui_logic.S`: screen composition (HOME /
  LOCK / HARNESS / CONSOLE / DEMO), the launcher tile grid, drawers, focus,
  hit-testing, and the capability-dispatching taps. Everything renders
  into an offscreen backbuffer and blits to the front buffer (below), so
  normal use has no tearing/flicker by construction.

Design tokens (`COL_INK`, `COL_CARD`, `COL_PAPER`, `COL_MUTED`,
`COL_ORANGE`, `COL_LILAC`, `COL_LIME`, `COL_SKY`, little-endian
RGBA8888) and the visual rules are in `docs/gui-spec.md` §3.2/§3.3 —
this document covers the *programming* surface.

> Scope note: the toolkit primitives draw **kernel-side screens only**.
> EL0 apps draw differently: `SYS_FB_INFO` (9) maps the framebuffer
> into the task's user window and returns {va, width, height, stride,
> fmt}; EL0 writes pixels directly there and calls `SYS_FB_FLUSH` (10)
> (cache clean + scanout trigger). `user/lib/libaina.S` wraps both
> (`aina_fb_info`/`aina_fb_flush`); `user/el0test.S` proves the path
> (draws a rect from EL0, reads it back). A windowed/mailbox EL0 UI
> on top of this is future work. "Launching an app" from
> the launcher therefore means opening a screen/drawer or dispatching a
> registered capability (§Capability Registry in `docs/gui-spec.md` §5);
> EL0 exec (`user/sh`, `user/init`) is driven by init/the shell, not yet
> by touch. Physical touch input is `#45`; today the same event handlers
> are driven by shell injection commands (`tap`, `kpd`, `touch`).

## Primitive API (`gui_fb_*`)

All coordinates are physical pixels (1440×2560 on device/QEMU). Colours
are RGBA8888 words (`0xAABBGGRR`). Every primitive clips against the
active geometry and is a no-op when no framebuffer is set up.

| Function | Signature | Notes |
|---|---|---|
| `gui_fb_init` | `(x0 = out_or_0) → x0 base, x1 w, x2 h, x3 stride` | `fb_info`; geometry source of truth — never hard-code dimensions in logic |
| `gui_fb_set_base` | `(x0 = base)` | retargets draws (backbuffer swap) |
| `gui_fb_flush` | `()` | cache clean + platform trigger |
| `gui_fb_clear` | `(w0 = rgba)` | fill whole frame |
| `gui_fb_draw_rect` | `(x, y, w, h, w4 = rgba)` | solid rectangle |
| `gui_fb_draw_rect_outline` | `(x, y, w, h, w4 = thick, w5 = rgba)` | 4-bar outline |
| `gui_fb_draw_text` | `(x, y, x2 = str, w3 = rgba, w4 = flags, w5 = scale)` | bitmap font; scale 2–5 typical, 22 for lock numerals |
| `gui_fb_draw_char` | `(x, y, w2 = ch, w3 = rgba, w4 = flags)` | single glyph (console rows) |
| `gui_fb_draw_dec` | `(x, y, x2 = val, w3 = rgba, w4 = flags, w5 = scale)` | unsigned decimal |
| `gui_fb_draw_hex` | `(x, y, x2 = val, w3 = rgba, w4 = flags, w5 = scale, w6 = digits)` | zero-padded hex |
| `gui_fb_draw_icon_scaled` | `(x, y, id, w3 = rgba, w4 = scale, w5 = bg)` | 28×28 line glyphs, ids 0–12; repaints scale×scale blocks over `bg` |

## Composition helpers (logic layer)

| Helper | Signature | Notes |
|---|---|---|
| `ui_tile_icon` | `(x, y, w, h, w4 = fill, w5 = icon_id, w6 = icon_col, x7 = label)` | WP7 tile: fill rect + centred 4× icon + PAPER label (scale 4) |
| `ui_kv_dec` / `ui_kv_hex` | `(x, y, x = label, x3 = val[, w4 = digits])` | `LABEL` + value in `COL_INK` (on accent fills) |
| `ui_kv_dec_p` / `ui_kv_hex_p` | same | PAPER variants for dark cards |

Labels are NUL-terminated ASCII in `.rodata`; the KV value is drawn at
`x + 96`, same baseline.

## State & event API (exported)

| Function | Purpose |
|---|---|
| `fb_ui_render()` | draw the active screen to the backbuffer, blit, flush |
| `ui_set_screen(n)` / `gui_set_screen(n)` | `0=HOME 1=LOCK 2=HARNESS 3=CONSOLE 4=DEMO`; renders |
| `ui_set_drawer(n)` / `gui_set_drawer(n)` | `0=CORE 1=CAPTURE 2=TOOLS 3=SYSTEM`; forces HOME; renders |
| `ui_set_focus(n)` / `gui_set_focus(n)` | focus box `0..5` (stored +1, 0 = none); renders |
| `ui_tap(x, y)` / `gui_tap(x, y)` | hit-test + dispatch; returns hit id (below) |
| `fb_console_putc(w0)` | UART capture into the console ring buffer |

### Double-buffer contract

`fb_ui_render` points `g_fb_base` at the backbuffer
(`gui_fb_set_base`), the active screen draws there, then
`ui_blit_backbuf` copies backbuffer → front buffer and calls
`gui_fb_flush`. Rules for new screens:

1. Draw only through `gui_fb_*`; never touch MMIO or the front buffer
   directly from logic.
2. End every screen function with `b ui_blit_backbuf`.
3. Every state change finishes by rendering (`ui_set_*` already do).

### Event loop

There is no blocking UI thread yet; events are dispatched synchronously
and each handler re-renders:

- **Shell injection (today):** `tap <x> <y>` → `ui_tap`;
  `kpd [<mask> [<hold_ms>]]` → keypad debounce → `kpd_dispatch_event`;
  `touch [x y res]` → Synaptics probe/decode → `ui_tap`.
- **Keypad events:** `1=NEXT` (focus+1), `2=PREV` (focus−1),
  `3=SELECT` (activate focused tile/drawer), `4=LONG` (≥600 ms,
  one-shot; toggles full-screen console).
- A physical touch/key driver (`#45`) will feed the same `ui_tap` /
  `kpd_dispatch_event` entry points; handlers must stay reentrant-safe
  and always end in a render.

### Hit ids (`ui_tap` return values)

| Id | Meaning |
|---|---|
| `-1` | miss (outside grid / gaps) |
| `0` | tap on LOCK/HARNESS/CONSOLE/DEMO screen → back to HOME |
| `1` | Harness tile → Harness Workspace + `status` query |
| `2` | Core/Phone/IRQ tiles (status query + focus) and passive tiles (Memory, eMMC, System tall) |
| `7` | Camera tile → CAPTURE drawer, Photos tile → CAPTURE, Shell tile → TOOLS, Settings tile → SYSTEM, drawer left card |
| `8` | drawer right card |

Tapping a drawer card or tile runs `llm_host_query`, which executes the
mapped capability through the registry (see `kernel/cap.S`) and shows
the result strip; the call counter (`CALLS`) increments.

## Launcher

HOME is the launcher: a 6×10 WP7 tile grid (§3.3 of the spec) with
hard-coded icon tiles (Harness, Core, Phone, Camera, Photos, IRQ,
Memory, eMMC, Console, System, Shell, Settings). "Launching" a tile:

- Harness → Harness Workspace screen (+ live `status` query)
- Camera/Photos → CAPTURE drawer · Shell → TOOLS drawer · Settings →
  SYSTEM drawer (tap again toggles the drawer closed)
- Console → full-screen console · Core/Phone/IRQ → status query + focus
- Drawer cards → capability invocation with result card

Closing any app/screen is the same gesture everywhere: tap (anywhere on
non-HOME screens returns HOME), `screen home`, or the keypad LONG/HOME
paths. There is no per-app window lifecycle yet — screens are global
state (`g_ui_screen`/`g_ui_drawer`/`g_ui_focus_p1`), which is the demo
scope. EL0 windows/compositing are future work tied to `#45`; the
raw EL0 draw path (mapped FB + flush, see scope note) exists today.

## Small EL0 example: fbhello

`user/fbhello.S` is the same idea from EL0: a standalone flat app
(`make fbhello` → `build/fbhello.aina`) that calls
`aina_fb_info()`/`aina_fb_flush()`, draws an ink background, orange
border, card panel, lime accent bar and a checker strip by writing
pixels into the mapped FB (its own `fb_rect`/`fb_pixel` loops over
the fbinfo va/stride), flushes, then reads sample pixels back and
prints `FBHELLO: PASS`. `tests/unit/test_fbhello.sh` installs it as
an init service via AINA-FS (`/bin/custom`) and checks the PASS line.
Use it as the template for EL0-drawn apps; kernel screens remain the
path for the built-in surfaces above.

## Small example: the DEMO screen

`ui_screen_demo` in `gui/logic/fb_ui_logic.S` (screen 4) is a complete
screen built *only* from the primitives/helpers above: title card +
accent bar, outlined panel, an accent button, a dark outlined button, a
`ui_tile_icon` tile, live `FOCUS`/`FB BASE` KV lines, and a footer.
View it:

```
ui 48000000        # QEMU fake framebuffer 1440x2560 (or real LK fb on device)
screen demo
```

Skeleton (title bar; the full screen is ~120 lines in the source):

```asm
ui_screen_demo:
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect                 // title card
    mov x0, #48
    mov x1, #48
    mov x2, #12
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect                 // accent bar
    mov x0, #76
    mov x1, #84
    adr x2, ui_demo_title
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    ; ... panel, buttons, tile, KV lines ...
    b ui_blit_backbuf
```

To add your own screen: write `ui_screen_<name>` following the skeleton,
add a dispatch case in `fb_ui_render` (`g_ui_screen` value), a shell
`screen <name>` argument, and pixel-peek expectations in
`tests/unit/test_fb.sh` — exactly how DEMO was added.

## Verification

`tests/unit/test_fb.sh` peeks every surface's pixels (HOME tiles, lock,
harness, drawers, and the DEMO screen's rect/outline/button/tile fills);
`tests/unit/test_gui.sh` drives `tap`/`kpd`/`touch`/`focus` end-to-end
and asserts hit ids, focus borders, and capability counters.
