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
RGBA8888) and the visual rules are in `docs/gui/spec.md` §3.2/§3.3 —
this document covers the *programming* surface.

> Scope note: the toolkit primitives draw **kernel-side screens only**.
> EL0 apps draw differently: `SYS_FB_INFO` (9) maps a framebuffer into
> the task's user window and returns {va, width, height, stride, fmt};
> EL0 writes pixels directly there and calls `SYS_FB_FLUSH` (10)
> (cache clean + scanout trigger). `user/lib/libaina.S` wraps both
> (`aina_fb_info`/`aina_fb_flush`); `user/el0test.S` and
> `user/fbhello.S` prove the direct path.
>
> **Windowed EL0 apps (#56, `kernel/win.S`)** go further: launched from
> the launcher (HOME "AppDemo" tile → `APP.DEMO` capability), an app
> draws into an offscreen kernel surface mapped by `SYS_FB_INFO`
> (window geometry, not full-screen), and `SYS_FB_FLUSH` composites
> the surface into the frontbuffer at the window rect. Touch taps are
> routed by the shell: inside the window they are queued to the app
> (`SYS_TOUCH_READ`, 35; window-local coords), outside they close the
> app (kill + HOME re-render). One windowed app at a time (demo
> scope). Physical touch input is `#45` (hardware-verified); the same
> handlers are also driven by shell injection (`tap`, `kpd`, `touch`).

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
| `ui_tile_icon` | `(x, y, w, h, w4 = fill, w5 = icon_id, w6 = icon_col, x7 = label)` | āinaUI tile: fill rect + centred 4× icon + PAPER label (scale 4) |
| `ui_kv_dec` / `ui_kv_hex` | `(x, y, x = label, x3 = val[, w4 = digits])` | `LABEL` + value in `COL_INK` (on accent fills) |
| `ui_kv_dec_p` / `ui_kv_hex_p` | same | PAPER variants for dark cards |

Labels are NUL-terminated ASCII in `.rodata`; the KV value is drawn at
`x + 96`, same baseline.

## State & event API (exported)

| Function | Purpose |
|---|---|
| `fb_ui_render()` | draw the active screen to the backbuffer, blit, flush |
| `ui_set_screen(n)` / `gui_set_screen(n)` | `0=HOME(Diagnostics) 1=LOCK 2=HARNESS 3=CONSOLE 4=DEMO 5=START 6=āinaUI 7=NOTES 8=CALC 9=FILES 10=CLOCK 11=SETTINGS 12=Stoundi`; renders |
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

- **Shell injection:** `tap <x> <y>` → window routing → `ui_tap`;
  `kpd [<mask> [<hold_ms>]]` → keypad debounce → `kpd_dispatch_event`;
  `touch [x y res]` → Synaptics probe/decode → window routing → `ui_tap`.
- **Keypad events:** `1=NEXT` (focus+1), `2=PREV` (focus−1),
  `3=SELECT` (activate focused tile/drawer), `4=LONG` (≥600 ms,
  one-shot; toggles full-screen console).
- **Physical touch:** the DSX driver (`#45`, hardware-verified
  2026-12-14) is polled from the shell idle loop; on the down-edge the
  tap is routed first (`win_touch_route`): inside a windowed app's
  rect it is queued to the app, outside it closes the app, otherwise
  it reaches `ui_tap` as before. The keypad feeds `kpd_dispatch_event`
  the same way (LONG closes a windowed app). Handlers must stay
  reentrant-safe and always end in a render.

### Hit ids (`ui_tap` return values)

| Id | Meaning |
|---|---|
| `-1` | miss (outside grid / gaps) |
| `0` | tap on LOCK/HARNESS/CONSOLE/DEMO screen → back to HOME |
| `1` | Harness tile → Harness Workspace + `status` query |
| `2` | Core/Phone/IRQ tiles (status query + focus) and passive tiles (Memory, eMMC, System tall) |
| `7` | Camera tile → CAPTURE drawer, Photos tile → CAPTURE, Shell tile → TOOLS, Settings tile → SYSTEM, drawer left card |
| `8` | drawer right card |
| `45` | AppDemo tile → launch windowed EL0 demo app (`APP.DEMO`) |
| `46` | tap/touch routed to (or closing) the windowed app |
| `47` | Stoundi tile → open built-in LLM app (screen 12) |
| `50..54` | Clock buttons: TZ−, TZ+, ALARM−, ALARM+, ARM toggle |
| `60..63` | Settings buttons: BRIGHT−, BRIGHT+, VOL−, VOL+ |
| `200` | LLM app DEL key |
| `201` | LLM app CLEAR key |
| `202` | LLM app ASK button |
| `203` | LLM app HOME button (return to āinaUI HOME) |
| ASCII | LLM app letter/space keys return their character code (`0x20`, `'a'..'z'`) |

Tapping a drawer card or tile runs `llm_host_query`, which executes the
mapped capability through the registry (see `kernel/cap.S`) and shows
the result strip; the call counter (`CALLS`) increments.

## Launcher

HOME is the launcher: a 6×10 āinaUI tile grid (§3.3 of the spec) with
hard-coded icon tiles (Harness, Core, Phone, Camera, Photos, IRQ,
Memory, eMMC, Console, System, Shell, Settings). "Launching" a tile:

- Harness → Harness Workspace screen (+ live `status` query)
- Camera/Photos → CAPTURE drawer · Shell → TOOLS drawer · Settings →
  SYSTEM drawer (tap again toggles the drawer closed)
- Console → full-screen console · Core/Phone/IRQ → status query + focus
- Drawer cards → capability invocation with result card
- Stoundi (row 6 left 2×1 cell, hit 47) → opens the built-in kernel-side
  LLM app (screen 12, `gui/logic/llm_app.S`): prompt card, reply card,
  on-screen QWERTY keyboard (letters return ASCII hits; DEL 200, CLEAR 201,
  ASK 202, HOME 203), and ASK runs `llm_host_query` against the resident
  EL0 LLM daemon, copying `SHM_REPLY`/`SHM_GEN` into the displayed reply
  (state 0=idle, 1=thinking, 2=reply, 3=error). Exercised by
  `tests/unit/test_llm_app.sh`
- AppDemo (row 6 right cell) → execs the embedded
  windowed EL0 demo app (`APP.DEMO`, `kernel/win.S`); its window is
  composited over HOME. Taps inside the window go to the app
  (`SYS_TOUCH_READ`); a tap outside, keypad LONG, or the app exiting
  closes it (kill + HOME re-render)

Closing any kernel screen is the same gesture everywhere: tap
(anywhere on non-HOME screens returns HOME), `screen home`, or the
keypad LONG/HOME paths. Windowed EL0 apps have a real lifecycle
(launch → run → kill/exit) but there is only one window at a time and
kernel screens remain global state
(`g_ui_screen`/`g_ui_drawer`/`g_ui_focus_p1`) — that is the demo scope.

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

## Windowed EL0 apps (compositor)

`kernel/win.S` manages one windowed EL0 app at a time:

- **Launch:** HOME "AppDemo" tile → `APP.DEMO` capability →
  `win_launch` execs the embedded flat app (`user/appdemo.S` via
  `user/appdemo_blob.S`) and records the owner pid + window rect
  (120, 520, 1200×1440 on the 1440×2560 panel).
- **Draw:** for the owner task, `SYS_FB_INFO` maps the offscreen
  surface (`user_map_fb_surface`) and returns window-local geometry
  (w/h/stride of the window). Other tasks keep the direct full-screen
  mapping. `SYS_FB_FLUSH` by the owner first composites the surface
  into the frontbuffer at the window rect, then runs the usual
  cache-clean + scanout trigger.
- **Input:** `SYS_TOUCH_READ` (35; `aina_touch_read(out, nonblock)` →
  `{u32 type, u32 x, u32 y, u32 seq}`, window-local coords, type
  1=down/2=up). Only the owner may read (`-ESRCH` otherwise); empty
  queue is `-EAGAIN` when nonblocking, else blocks (yielding) for an
  event. The shell routes taps by rect (`win_touch_route`): inside →
  queued, outside → close; keypad LONG also closes; app self-exit is
  reaped by `win_poll` in the shell idle loop (HOME re-render).
- **Example:** `user/appdemo.S` (`make appdemo`) draws a āinaUI card,
  cycles its accent square per tap, and grows a tap bar. Exercised
  end-to-end by `tests/unit/test_appdemo.sh` (launch → orange accent
  → in-window tap → lime accent → outside-tap close → relaunch).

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
