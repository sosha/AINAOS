// gui/logic/fb_ui_logic.S — Diagnostic console capture & Slab-Metro tile dashboard (#38 / docs/gui-spec.md).
// Phase 2: logic only. All framebuffer access goes through the gui_fb_*
// bridge wrappers (gui/bridge/fb_hw_bridge.S); geometry comes from
// gui_fb_init (fb_info), never from geometry immediates.
//
// Captures every character passed to uart_putc into a 28x52 ring buffer (works
// without a serial cable) and renders the Slab-Metro diagnostic screen through the gui_fb_* bridge
// using RGBA8888 little-endian (0xAABBGGRR) tokens.

.equ CON_COLS,       52
.equ CON_ROWS,       28
.equ CON_ROW_STRIDE, 64              // power-of-2 stride for fast row indexing

// Design tokens from docs/gui-spec.md encoded as little-endian RGBA8888 (0xAABBGGRR):
.equ COL_INK,        0xFF141414      // #141414
.equ COL_PAPER,      0xFFE8F0F3      // #F3F0E8
.equ COL_MUTED,      0xFFBCC5C9      // #C9C5BC
.equ COL_ORANGE,     0xFF2B6AFF      // #FF6A2B
.equ COL_LILAC,      0xFFFFB8C8      // #C8B8FF
.equ COL_LIME,       0xFF5EFFDF      // #DFFF5E
.equ COL_SKY,        0xFFFFD47F      // #7FD4FF
.equ COL_CARD,       0xFF1E1E1E      // #1E1E1E

// HOME / START tokens (#138): clean-blue Metro on cool white. Diagnostics
// tokens above are unchanged and remain in use on screen 0 only.
.equ COL_HOME_BG,    0xFFFDFAF7      // #F7FAFD cool-white canvas
.equ COL_HOME_CARD,  0xFFFFFFFF      // #FFFFFF white app tile
.equ COL_BLUE,       0xFFD47800      // #0078D4 primary accent / live tiles
.equ COL_BLUE_DEEP,  0xFF9E5A00      // #005A9E pressed/focus outline, small text
.equ COL_BLUE_SOFT,  0xFFFBF2E6      // #E6F2FB focus fill (reserved)
.equ COL_HOME_INK,   0xFF141414      // #141414 text on white tiles
.equ COL_HOME_MUTED, 0xFF7B6B5B      // #5B6B7B secondary labels / status strip
.equ COL_HAIRLINE,   0xFFEFE4D9      // #D9E4EF status rule / card border

.macro LOAD_U32 reg, val
    movz \reg, #((\val) >> 16) & 0xFFFF, lsl #16
    movk \reg, #(\val) & 0xFFFF
.endm

.section .bss
.balign 8
.global g_con_buf
g_con_buf:
    .zero (CON_ROWS * CON_ROW_STRIDE)
.global g_con_head
g_con_head:
    .zero 4
.global g_con_count
g_con_count:
    .zero 4
.global g_con_cur_row
g_con_cur_row:
    .zero 4
.global g_con_col
g_con_col:
    .zero 4
.global g_ui_screen
g_ui_screen:
    .zero 4                          // 0=HOME/diagnostics, 1=LOCK, 2=HARNESS, 3=CONSOLE, 4=DEMO (#56), 5=START, 6=LUMEN HOME (Phase 3)
g_lumen_boot_set:
    .zero 4                          // 1 once boot default (screen 6) applied
.global g_ui_drawer
g_ui_drawer:
    .zero 4                          // 0=CORE, 1=CAPTURE, 2=TOOLS, 3=SYSTEM
.global g_ui_focus_p1
g_ui_focus_p1:
    .zero 4                          // 0=none, 1..6 = focus index + 1
.global g_home_focus
g_home_focus:
    .zero 4                          // HOME (screen 5) keypad focus tile 0..13 (#138)
.global g_home_focus_set
g_home_focus_set:
    .zero 4                          // 1 once HOME focus has been moved/shown
// ---- PDA app state (#49): Notes / Calculator / Files screens ----
.global g_notes_buf
g_notes_buf:
    .zero 128                        // 4 slots x 32 bytes (NUL-terminated, shell `note` sets)
.global g_note_focus
g_note_focus:
    .zero 4                          // focused notes slot 0..3
.global g_calc_entry
g_calc_entry:
    .zero 4                          // current input magnitude
.global g_calc_acc
g_calc_acc:
    .zero 4                          // accumulator / last result (signed)
.global g_calc_op
g_calc_op:
    .zero 4                          // pending op: 0 none, 1 +, 2 -, 3 *, 4 /
.global g_calc_fresh
g_calc_fresh:
    .zero 4                          // 1 = next digit replaces entry (display shows acc)
.global g_files_count
g_files_count:
    .zero 4                          // GPT entries shown by Files screen (0 = no valid GPT)
ui_clock_buf:
    .skip 16                         // "HH:MM:SS" scratch for clock/lock renders
ui_clock_tzbuf:
    .skip 24                         // "TZ +HH:MM" scratch
ui_lock_hr_buf:
    .skip 3                          // lock hour "HH"
ui_lock_min_buf:
    .skip 3                          // lock minute "MM"
.global g_con_row_col
g_con_row_col:
    .zero (CON_ROWS * 4)             // per-row RGBA8888 ANSI SGR color (0 = default COL_PAPER)
.global g_con_cur_fg
g_con_cur_fg:
    .zero 4                          // active SGR RGBA8888 color (0 = COL_PAPER)
.global g_con_esc_st
g_con_esc_st:
    .zero 4                          // 0=plain, 1=saw ESC, 2=inside CSI '['
.global g_con_esc_val
g_con_esc_val:
    .zero 4                          // parsed decimal CSI/SGR parameter
.global g_ui_fb_width
g_ui_fb_width:
    .zero 4                          // cached fb_info width (set by fb_ui_render)
.global g_ui_fb_height
g_ui_fb_height:
    .zero 4                          // cached fb_info height
.global g_ui_fb_stride
g_ui_fb_stride:
    .zero 4                          // cached fb_info stride (front == back assert)

.section .text
.align 4

// con_advance_row — helper macro/internal for fb_console_putc (clobbers x9-x15)
.type con_newline, @function
con_newline:
    adrp x9, g_con_cur_row
    add x9, x9, :lo12:g_con_cur_row
    ldr w10, [x9]
    add w10, w10, #1
    cmp w10, #CON_ROWS
    b.lo 1f
    sub w10, w10, #CON_ROWS
1:
    str w10, [x9]

    adrp x11, g_con_col
    add x11, x11, :lo12:g_con_col
    str wzr, [x11]

    // Clear new line head byte & apply active SGR color to new row
    adrp x12, g_con_buf
    add x12, x12, :lo12:g_con_buf
    lsl x13, x10, #6
    strb wzr, [x12, x13]

    adrp x12, g_con_cur_fg
    add x12, x12, :lo12:g_con_cur_fg
    ldr w13, [x12]
    adrp x14, g_con_row_col
    add x14, x14, :lo12:g_con_row_col
    str w13, [x14, x10, lsl #2]

    // Update count (max CON_ROWS) & head when full
    adrp x11, g_con_count
    add x11, x11, :lo12:g_con_count
    ldr w12, [x11]
    cbnz w12, 2f
    mov w12, #1                      // first newline starts row 1 (count was 0 -> now 2)
2:
    cmp w12, #CON_ROWS
    b.hs 3f
    add w12, w12, #1
    str w12, [x11]
    ret
3:
    adrp x11, g_con_head
    add x11, x11, :lo12:g_con_head
    ldr w12, [x11]
    add w12, w12, #1
    cmp w12, #CON_ROWS
    b.lo 4f
    sub w12, w12, #CON_ROWS
4:
    str w12, [x11]
    ret

// fb_console_putc(w0 = ch) — capture character into diagnostic console ring.
// Handles \r, \n, \b, \t, ANSI \033[K (clear to EOL) and \033[3Xm SGR colors (#42).
// Strict leaf contract: preserves x1-x8 and x19-x30; clobbers only x0, x9-x15.
.global fb_console_putc
.type fb_console_putc, @function
fb_console_putc:
    and w0, w0, #0xff

    // Check active ESC / CSI escape parser state
    adrp x9, g_con_esc_st
    add x9, x9, :lo12:g_con_esc_st
    ldr w10, [x9]
    cbz w10, con_plain

    cmp w10, #1
    b.ne con_in_csi
    // Saw 0x1B: '[' starts CSI, anything else cancels
    cmp w0, #'['
    b.ne con_esc_reset
    mov w10, #2
    str w10, [x9]
    adrp x11, g_con_esc_val
    add x11, x11, :lo12:g_con_esc_val
    str wzr, [x11]
    ret

con_in_csi:
    // Digits 0..9 accumulate SGR parameter
    cmp w0, #'0'
    b.lo con_csi_check_sep
    cmp w0, #'9'
    b.hi con_csi_check_sep
    adrp x11, g_con_esc_val
    add x11, x11, :lo12:g_con_esc_val
    ldr w12, [x11]
    mov w13, #10
    mul w12, w12, w13
    sub w14, w0, #'0'
    add w12, w12, w14
    str w12, [x11]
    ret

con_csi_check_sep:
    cmp w0, #0x40
    b.lo con_csi_ignore              // ';', '?' etc. stay in CSI
    // Final byte (0x40..0x7E) finishes CSI sequence
    str wzr, [x9]
    cmp w0, #'K'
    b.eq con_csi_erase_eol
    cmp w0, #'m'
    b.ne con_esc_done

    // Map ANSI SGR code -> Slab-Metro RGBA8888 token (#42)
    adrp x11, g_con_esc_val
    add x11, x11, :lo12:g_con_esc_val
    ldr w12, [x11]
    mov w13, #0                      // 0 -> COL_PAPER
    cmp w12, #0
    b.eq con_set_sgr
    cmp w12, #37
    b.eq con_set_sgr
    cmp w12, #31
    b.ne 1f
    LOAD_U32 w13, COL_ORANGE
    b con_set_sgr
1:
    cmp w12, #32
    b.eq 2f
    cmp w12, #33
    b.ne 3f
2:
    LOAD_U32 w13, COL_LIME
    b con_set_sgr
3:
    cmp w12, #35
    b.ne 4f
    LOAD_U32 w13, COL_LILAC
    b con_set_sgr
4:
    cmp w12, #34
    b.eq 5f
    cmp w12, #36
    b.ne con_esc_done
5:
    LOAD_U32 w13, COL_SKY
con_set_sgr:
    adrp x10, g_con_cur_fg
    add x10, x10, :lo12:g_con_cur_fg
    str w13, [x10]
    adrp x11, g_con_cur_row
    add x11, x11, :lo12:g_con_cur_row
    ldr w12, [x11]
    adrp x14, g_con_row_col
    add x14, x14, :lo12:g_con_row_col
    str w13, [x14, x12, lsl #2]
con_esc_done:
    ret

con_csi_erase_eol:
    adrp x11, g_con_cur_row
    add x11, x11, :lo12:g_con_cur_row
    ldr w12, [x11]
    adrp x13, g_con_col
    add x13, x13, :lo12:g_con_col
    ldr w14, [x13]
    adrp x15, g_con_buf
    add x15, x15, :lo12:g_con_buf
    lsl x12, x12, #6
    add x15, x15, x12
    strb wzr, [x15, x14]
    ret

con_csi_ignore:
    ret
con_esc_reset:
    str wzr, [x9]
    // Fall through cleanly to process plain character

con_plain:
    cmp w0, #0x1b                    // ESC starts ANSI sequence filter
    b.ne 10f
    mov w10, #1
    str w10, [x9]
    ret
10:
    cmp w0, #0x09                    // '\t' -> replace with spaces
    b.ne 11f
    mov w0, #' '
11:
    cmp w0, #0x0d                    // '\r'
    b.ne 1f
    adrp x9, g_con_col
    add x9, x9, :lo12:g_con_col
    str wzr, [x9]
    ret
1:
    cmp w0, #0x0a                    // '\n'
    b.eq con_newline
    cmp w0, #0x08                    // '\b'
    b.ne 2f
    adrp x9, g_con_col
    add x9, x9, :lo12:g_con_col
    ldr w10, [x9]
    cbz w10, 9f
    sub w10, w10, #1
    str w10, [x9]
    adrp x11, g_con_cur_row
    add x11, x11, :lo12:g_con_cur_row
    ldr w12, [x11]
    adrp x13, g_con_buf
    add x13, x13, :lo12:g_con_buf
    lsl x12, x12, #6
    add x13, x13, x12
    strb wzr, [x13, x10]
9:
    ret
2:
    // Ignore other control bytes
    cmp w0, #0x20
    b.lo 9b
    cmp w0, #0x7e
    b.hi 9b

    // Ensure g_con_count >= 1 on first character
    adrp x9, g_con_count
    add x9, x9, :lo12:g_con_count
    ldr w10, [x9]
    cbnz w10, 3f
    mov w10, #1
    str w10, [x9]
3:
    adrp x9, g_con_col
    add x9, x9, :lo12:g_con_col
    ldr w10, [x9]
    cmp w10, #CON_COLS
    b.lo 4f
    // Line wrap cleanly
    stp x0, x30, [sp, #-16]!
    bl con_newline
    ldp x0, x30, [sp], #16
    adrp x9, g_con_col
    add x9, x9, :lo12:g_con_col
    ldr w10, [x9]
4:
    adrp x11, g_con_cur_row
    add x11, x11, :lo12:g_con_cur_row
    ldr w12, [x11]
    adrp x13, g_con_buf
    add x13, x13, :lo12:g_con_buf
    lsl x12, x12, #6
    add x13, x13, x12
    strb w0, [x13, x10]
    add w10, w10, #1
    strb wzr, [x13, x10]
    str w10, [x9]
    ret

// ui_kv_hex(x0 = x, x1 = y, x2 = label, x3 = val, w4 = digits) — draw "LABEL" + hex in COL_INK
.type ui_kv_hex, @function
ui_kv_hex:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                      // x
    mov x20, x1                      // y
    mov x21, x3                      // val
    mov w22, w4                      // digits

    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text

    add x0, x19, #96                 // 6 chars * 16 px
    mov x1, x20
    mov x2, x21
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    mov w6, w22
    bl gui_fb_draw_hex

    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// Paper-colour variants for dark Metro cards (#125): same layout as
// ui_kv_hex/ui_kv_dec, but text/value use COL_PAPER on COL_CARD.
.type ui_kv_hex_p, @function
ui_kv_hex_p:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x3
    mov w22, w4

    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text

    add x0, x19, #96
    mov x1, x20
    mov x2, x21
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #2
    mov w6, w22
    bl gui_fb_draw_hex

    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.type ui_kv_dec_p, @function
ui_kv_dec_p:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    stp x3, xzr, [sp, #-16]!

    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text

    ldp x2, xzr, [sp], #16
    add x0, x19, #96
    mov x1, x20
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_dec

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ui_kv_dec(x0 = x, x1 = y, x2 = label, x3 = val) — draw "LABEL" + dec in COL_INK
.type ui_kv_dec, @function
ui_kv_dec:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    stp x3, xzr, [sp, #-16]!

    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text

    ldp x2, xzr, [sp], #16
    add x0, x19, #96
    mov x1, x20
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_dec

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ui_tile_icon(x0=x, x1=y, x2=w, x3=h, w4=fill, w5=icon_id,
//              w6=icon_col, x7=label) — WP7 tile: fill, centred icon, label.
ui_tile_icon:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov w23, w4
    mov w24, w5
    mov w25, w6
    mov x26, x7

    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov w4, w23
    bl gui_fb_draw_rect

    sub x0, x21, #112
    lsr x0, x0, #1
    add x0, x0, x19
    add x1, x20, #50
    mov x2, x24
    mov w3, w25
    mov w4, #4
    mov w5, w23
    bl gui_fb_draw_icon_scaled

    add x0, x19, #16
    add x1, x20, x22
    sub x1, x1, #56
    mov x2, x26
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ui_tile_app(x0=x, x1=y, x2=w, x3=h, w4=fill, w5=icon_id (-1 = none),
//             w6=icon_col, x7=label, w8=label_col) — HOME/START tile (#138).
// Sibling of ui_tile_icon (Diagnostics uses that one unchanged): flat fill,
// optional centred 4x icon, hairline border on non-blue fills, and a
// lower-left label in the caller's colour (white cards take ink labels,
// which ui_tile_icon's hard-coded COL_PAPER cannot express).
.type ui_tile_app, @function
ui_tile_app:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, xzr, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov w23, w4
    mov w24, w5
    mov w25, w6
    mov x26, x7
    mov w27, w8

    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov w4, w23
    bl gui_fb_draw_rect

    LOAD_U32 w9, COL_BLUE
    cmp w23, w9
    b.eq 1f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov w4, #2
    LOAD_U32 w5, COL_HAIRLINE
    bl gui_fb_draw_rect_outline
1:
    cmn w24, #1
    b.eq 2f
    sub x0, x21, #112
    lsr x0, x0, #1
    add x0, x0, x19
    add x1, x20, #50
    mov x2, x24
    mov w3, w25
    mov w4, #4
    mov w5, w23
    bl gui_fb_draw_icon_scaled
2:
    add x0, x19, #16
    add x1, x20, x22
    sub x1, x1, #56
    mov x2, x26
    mov w3, w27
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    ldp x27, xzr, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// gui_fb_draw_icon_scaled(x0=x, x1=y, x2=id, w3=col, w4=scale, w5=bg)
// Draws the 28x28 icon, snapshots it, then repaints scale x scale blocks in
// place, skipping background pixels. Keeps the tile glyphs crisp at 4x.
gui_fb_draw_icon_scaled:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x26, x2
    mov w21, w3
    mov w22, w4
    mov w23, w5

    mov x0, x19
    mov x1, x20
    mov x2, x26
    mov w3, w21
    bl gui_fb_draw_icon

    mov x0, #0
    bl gui_fb_init                   // x0=base, w1=width, w3=stride (Phase 2 stride fix)
    mov x9, x0
    mov x10, x1
    mul x10, x20, x10
    add x10, x10, x19
    lsl x10, x10, #2
    add x9, x9, x10
    sub x24, x3, #112                // row_advance = stride - 28*4 (computed)

    adrp x28, icon_snap
    add x28, x28, :lo12:icon_snap
    mov x27, #28                     // 28 rows
1:
    mov x10, #28                     // 28 px per row (112 bytes)
2:
    ldr w11, [x9], #4
    str w11, [x28], #4
    subs x10, x10, #1
    b.ne 2b
    mov x10, x24                     // + row_advance (stride - 28*4)
    add x9, x9, x10
    subs x27, x27, #1
    b.ne 1b

    mov x24, #0                      // sy
2:
    mov x25, #0                      // sx
3:
    mov x9, #28
    mul x9, x24, x9
    add x9, x9, x25
    lsl x9, x9, #2
    adrp x10, icon_snap
    add x10, x10, :lo12:icon_snap
    ldr w12, [x10, x9]
    cmp w12, w23
    b.eq 4f
    mul x0, x25, x22
    add x0, x0, x19
    mul x1, x24, x22
    add x1, x1, x20
    mov x2, x22
    mov x3, x22
    mov w4, w21
    bl gui_fb_draw_rect
4:
    add x25, x25, #1
    cmp x25, #28
    b.lo 3b
    add x24, x24, #1
    cmp x24, #28
    b.lo 2b

    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .bss
.balign 16
icon_snap:
    .zero (28 * 28 * 4)
.section .text

// gui_fb_draw_icon(x0=x, x1=y, x2=icon_id, w3=col) — 2px monochrome geometric icons
// Preserves x19-x30.
.global gui_fb_draw_icon
.type gui_fb_draw_icon, @function
gui_fb_draw_icon:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    mov x19, x0                      // base x
    mov x20, x1                      // base y
    mov w21, w3                      // color
    mov x22, x2                      // icon id

    // Always draw crisp 28x28 outer 2px geometric motif per icon_id
    cbz x22, icon_core
    cmp x22, #1
    b.eq icon_irq
    cmp x22, #2
    b.eq icon_mmu
    cmp x22, #3
    b.eq icon_chip
    cmp x22, #4
    b.eq icon_signal
    cmp x22, #5
    b.eq icon_wifi
    cmp x22, #6
    b.eq icon_battery
    cmp x22, #7
    b.eq icon_slash
    cmp x22, #8
    b.eq icon_phone
    cmp x22, #9
    b.eq icon_camera
    cmp x22, #10
    b.eq icon_photos
    cmp x22, #11
    b.eq icon_terminal
    cmp x22, #12
    b.eq icon_gear
    b icon_slash

icon_core:
    // Concentric 2px rings (CPU/AINA core)
    mov x0, x19
    mov x1, x20
    mov x2, #28
    mov x3, #28
    mov w4, #2
    mov w5, w21
    bl gui_fb_draw_rect_outline
    add x0, x19, #8
    add x1, x20, #8
    mov x2, #12
    mov x3, #12
    mov w4, w21
    bl gui_fb_draw_rect
    b icon_done

icon_irq:
    // Step pulse waveform (2px stroke)
    mov x0, x19
    add x1, x20, #16
    mov x2, #8
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #8
    add x1, x20, #4
    mov x2, #2
    mov x3, #14
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #8
    add x1, x20, #4
    mov x2, #10
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #18
    add x1, x20, #4
    mov x2, #2
    mov x3, #20
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #18
    add x1, x20, #22
    mov x2, #10
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    b icon_done

icon_mmu:
    // 2x2 page-table grid (2px outline + cross)
    mov x0, x19
    mov x1, x20
    mov x2, #28
    mov x3, #28
    mov w4, #2
    mov w5, w21
    bl gui_fb_draw_rect_outline
    add x0, x19, #13
    mov x1, x20
    mov x2, #2
    mov x3, #28
    mov w4, w21
    bl gui_fb_draw_rect
    mov x0, x19
    add x1, x20, #13
    mov x2, #28
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    b icon_done

icon_chip:
    // eMMC/storage block with top notch
    add x0, x19, #4
    mov x1, x20
    mov x2, #20
    mov x3, #28
    mov w4, #2
    mov w5, w21
    bl gui_fb_draw_rect_outline
    add x0, x19, #9
    add x1, x20, #6
    mov x2, #10
    mov x3, #6
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #9
    add x1, x20, #16
    mov x2, #10
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect

// Signal bars, 4 ascending bars bottom-aligned in the 28x28 cell (#124).
icon_signal:
    mov x23, #0
icon_sig_loop:
    mov x24, #7
    mul x24, x24, x23                // x offset = 7*idx
    mov x25, #5
    mul x25, x25, x23
    add x25, x25, #8                 // bar height = 8 + 5*idx
    mov x0, x19
    add x0, x0, x24
    add x1, x20, #28
    sub x1, x1, x25
    mov x2, #5
    mov x3, x25
    mov w4, w21
    bl gui_fb_draw_rect
    add x23, x23, #1
    cmp x23, #4
    b.lo icon_sig_loop
    b icon_done

// Wifi glyph: dot + two stacked arc segments.
icon_wifi:
    mov x0, x19
    add x0, x0, #12
    add x1, x20, #22
    mov x2, #4
    mov x3, #4
    mov w4, w21
    bl gui_fb_draw_rect
    mov x0, x19
    add x0, x0, #7
    add x1, x20, #17
    mov x2, #14
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    mov x0, x19
    add x0, x0, #6
    add x1, x20, #15
    mov x2, #2
    mov x3, #3
    mov w4, w21
    bl gui_fb_draw_rect
    mov x0, x19
    add x0, x0, #20
    add x1, x20, #15
    mov x2, #2
    mov x3, #3
    mov w4, w21
    bl gui_fb_draw_rect
    mov x0, x19
    add x0, x0, #3
    add x1, x20, #11
    mov x2, #22
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    mov x0, x19
    add x0, x0, #2
    add x1, x20, #9
    mov x2, #2
    mov x3, #3
    mov w4, w21
    bl gui_fb_draw_rect
    mov x0, x19
    add x0, x0, #24
    add x1, x20, #9
    mov x2, #2
    mov x3, #3
    mov w4, w21
    bl gui_fb_draw_rect
    b icon_done

// Battery outline + nub, unfilled (battery state unknown, #124).
icon_battery:
    mov x0, x19
    add x1, x20, #7
    mov x2, #24
    mov x3, #14
    mov w4, #2
    mov w5, w21
    bl gui_fb_draw_rect_outline
    mov x0, x19
    add x0, x0, #24
    add x1, x20, #11
    mov x2, #3
    mov x3, #6
    mov w4, w21
    bl gui_fb_draw_rect
    b icon_done

// Diagonal slash across the 28x28 cell (crossed-out indicator, #124).
icon_slash:
    mov x23, #0                      // step 0..24
    mov x24, #26                     // y start (bottom-left)
    mov x25, #0                      // x start
icon_slash_loop:
    mov x0, x19
    add x0, x0, x25
    mov x1, x20
    add x1, x1, x24
    mov x2, #3
    mov x3, #3
    mov w4, w21
    bl gui_fb_draw_rect
    add x25, x25, #3
    sub x24, x24, #3
    add x23, x23, #3
    cmp x23, #27
    b.lo icon_slash_loop
    b icon_done

// Phone handset: diagonal ear/mouth cups joined by a grip (#125).
icon_phone:
    add x0, x19, #20
    add x1, x20, #2
    mov x2, #6
    mov x3, #8
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #16
    add x1, x20, #8
    mov x2, #6
    mov x3, #6
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #11
    add x1, x20, #13
    mov x2, #6
    mov x3, #6
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #6
    add x1, x20, #17
    mov x2, #6
    mov x3, #6
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #2
    add x1, x20, #22
    mov x2, #6
    mov x3, #5
    mov w4, w21
    bl gui_fb_draw_rect
    b icon_done

// Camera: body, top hump, lens ring and dot.
icon_camera:
    mov x0, x19
    add x1, x20, #8
    mov x2, #24
    mov x3, #16
    mov w4, #2
    mov w5, w21
    bl gui_fb_draw_rect_outline
    add x0, x19, #9
    add x1, x20, #4
    mov x2, #10
    mov x3, #4
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #9
    add x1, x20, #12
    mov x2, #10
    mov x3, #10
    mov w4, #2
    mov w5, w21
    bl gui_fb_draw_rect_outline
    add x0, x19, #13
    add x1, x20, #16
    mov x2, #3
    mov x3, #3
    mov w4, w21
    bl gui_fb_draw_rect
    b icon_done

// Photos: frame with sun and mountain blocks.
icon_photos:
    mov x0, x19
    add x1, x20, #4
    mov x2, #24
    mov x3, #20
    mov w4, #2
    mov w5, w21
    bl gui_fb_draw_rect_outline
    add x0, x19, #5
    add x1, x20, #8
    mov x2, #5
    mov x3, #5
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #4
    add x1, x20, #19
    mov x2, #8
    mov x3, #3
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #10
    add x1, x20, #16
    mov x2, #5
    mov x3, #3
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #15
    add x1, x20, #13
    mov x2, #4
    mov x3, #3
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #18
    add x1, x20, #19
    mov x2, #6
    mov x3, #3
    mov w4, w21
    bl gui_fb_draw_rect
    b icon_done

// Terminal: outlined pane, '>' prompt and cursor block.
icon_terminal:
    mov x0, x19
    add x1, x20, #4
    mov x2, #24
    mov x3, #20
    mov w4, #2
    mov w5, w21
    bl gui_fb_draw_rect_outline
    add x0, x19, #6
    add x1, x20, #9
    mov x2, #4
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #8
    add x1, x20, #11
    mov x2, #2
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #6
    add x1, x20, #13
    mov x2, #4
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #12
    add x1, x20, #17
    mov x2, #10
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    b icon_done

// Settings: three slider rails with offset knobs.
icon_gear:
    mov x0, x19
    add x1, x20, #6
    mov x2, #24
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #16
    add x1, x20, #3
    mov x2, #4
    mov x3, #8
    mov w4, w21
    bl gui_fb_draw_rect
    mov x0, x19
    add x1, x20, #13
    mov x2, #24
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #6
    add x1, x20, #10
    mov x2, #4
    mov x3, #8
    mov w4, w21
    bl gui_fb_draw_rect
    mov x0, x19
    add x1, x20, #20
    mov x2, #24
    mov x3, #2
    mov w4, w21
    bl gui_fb_draw_rect
    add x0, x19, #12
    add x1, x20, #17
    mov x2, #4
    mov x3, #8
    mov w4, w21
    bl gui_fb_draw_rect
    b icon_done

icon_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_ui_render() — Render Slab-Metro diagnostic dashboard (double-buffered) and flush.
.global fb_ui_render
.type fb_ui_render, @function
fb_ui_render:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x0, #0
    bl gui_fb_init                   // x0=front base, w1=width, w2=height, w3=stride
    mov x25, x0                      // x25 = real frontbuffer base
    cbz x25, ui_ret_early

    // Cache fb_info geometry for layout (Phase 2: no geometry immediates here).
    adrp x9, g_ui_fb_width
    add x9, x9, :lo12:g_ui_fb_width
    str w1, [x9]
    adrp x9, g_ui_fb_height
    add x9, x9, :lo12:g_ui_fb_height
    str w2, [x9]
    adrp x9, g_ui_fb_stride
    add x9, x9, :lo12:g_ui_fb_stride
    str w3, [x9]

    // Render offscreen in the board backbuffer for tear-free composition (#56).
    adrp x10, g_board_backbuffer_base
    add x10, x10, :lo12:g_board_backbuffer_base
    ldr x26, [x10]
    cbz x26, ui_ret_early
    mov x0, x26
    bl gui_fb_set_base

    // Boot default: Lumen HOME (screen 6) on the first render only (Phase 3).
#ifndef LUMEN_BOOT_OFF
    adrp x10, g_lumen_boot_set
    add x10, x10, :lo12:g_lumen_boot_set
    ldr w11, [x10]
    cbnz w11, 1f
    mov w11, #1
    str w11, [x10]
    adrp x10, g_ui_screen
    add x10, x10, :lo12:g_ui_screen
    mov w11, #6
    str w11, [x10]
1:
#endif
    adrp x10, g_ui_screen
    add x10, x10, :lo12:g_ui_screen
    ldr w10, [x10]
    cmp w10, #1
    b.eq ui_screen_lock
    cmp w10, #2
    b.eq ui_screen_harness
    cmp w10, #3
    b.eq ui_screen_console
    cmp w10, #4
    b.eq ui_screen_demo
    cmp w10, #5
    b.eq ui_screen_start
    cmp w10, #6
    b.eq ui_screen_home_tramp
    cmp w10, #7
    b.eq ui_screen_notes
    cmp w10, #8
    b.eq ui_screen_calc
    cmp w10, #9
    b.eq ui_screen_files
    cmp w10, #10
    b.eq ui_screen_clock
    cmp w10, #11
    b.eq ui_screen_settings

    // Screen 0: HOME (Metro Panorama + Accordion Drawers)
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear

    // Top Status Strip (y=0..84)
    mov x0, #0
    mov x1, #82
    adrp x2, g_ui_fb_width
    add x2, x2, :lo12:g_ui_fb_width
    ldr w2, [x2]                     // full width from fb_info (no geometry immediate)
    mov x3, #3
    LOAD_U32 w4, COL_MUTED
    bl gui_fb_draw_rect

    mov x0, #48
    mov x1, #28
    adr x2, ui_top_left
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    // Top-right status: phone-style indicators (#124). Declarative until
    // modem/charger drivers exist: both SIMs show crossed-out signal,
    // wifi is off, battery outline is unfilled.
    mov x0, #1156
    mov x1, #26
    mov x2, #4                      // signal bars
    LOAD_U32 w3, COL_MUTED
    bl gui_fb_draw_icon
    mov x0, #1156
    mov x1, #26
    mov x2, #7                      // slash: no service
    LOAD_U32 w3, COL_ORANGE
    bl gui_fb_draw_icon

    mov x0, #1156
    mov x1, #58
    adr x2, ui_sim1
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #1
    bl gui_fb_draw_text

    mov x0, #1228
    mov x1, #26
    mov x2, #4
    LOAD_U32 w3, COL_MUTED
    bl gui_fb_draw_icon
    mov x0, #1228
    mov x1, #26
    mov x2, #7
    LOAD_U32 w3, COL_ORANGE
    bl gui_fb_draw_icon

    mov x0, #1228
    mov x1, #58
    adr x2, ui_sim2
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #1
    bl gui_fb_draw_text

    mov x0, #1300
    mov x1, #26
    mov x2, #5                      // wifi glyph
    LOAD_U32 w3, COL_MUTED
    bl gui_fb_draw_icon
    mov x0, #1300
    mov x1, #26
    mov x2, #7                      // wifi off
    LOAD_U32 w3, COL_ORANGE
    bl gui_fb_draw_icon

    mov x0, #1352
    mov x1, #26
    mov x2, #6                      // battery outline, unfilled
    LOAD_U32 w3, COL_MUTED
    bl gui_fb_draw_icon

    // WP7 pivot header (#125 tranche 3): pivot titles select the drawer
    // (0=CORE grid, 1=CAPTURE, 2=TOOLS, 3=SYSTEM). Active title is PAPER
    // with its accent underline; inactive titles are MUTED. Band y 92..252;
    // the tile grid starts at y=252. Ranges mirror tap_home's pivot test.
    adrp x9, g_ui_drawer
    add x9, x9, :lo12:g_ui_drawer
    ldr w19, [x9]                    // active drawer id (callee-saved)
    // CORE @x=10 w=192, accent orange
    mov x0, #10
    mov x1, #150
    adr x2, ui_piv_core
    LOAD_U32 w12, COL_PAPER
    LOAD_U32 w13, COL_MUTED
    cmp w19, #0
    csel w3, w12, w13, eq
    mov w4, #0
    mov w5, #6
    bl gui_fb_draw_text
    cmp w19, #0
    b.ne 1f
    mov x0, #10
    mov x1, #214
    mov x2, #192
    mov x3, #6
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
1:
    // CAPTURE @x=250 w=336, accent lilac
    mov x0, #250
    mov x1, #150
    adr x2, ui_piv_cap
    LOAD_U32 w12, COL_PAPER
    LOAD_U32 w13, COL_MUTED
    cmp w19, #1
    csel w3, w12, w13, eq
    mov w4, #0
    mov w5, #6
    bl gui_fb_draw_text
    cmp w19, #1
    b.ne 1f
    mov x0, #250
    mov x1, #214
    mov x2, #336
    mov x3, #6
    LOAD_U32 w4, COL_LILAC
    bl gui_fb_draw_rect
1:
    // TOOLS @x=634 w=240, accent lime
    mov x0, #634
    mov x1, #150
    adr x2, ui_piv_tools
    LOAD_U32 w12, COL_PAPER
    LOAD_U32 w13, COL_MUTED
    cmp w19, #2
    csel w3, w12, w13, eq
    mov w4, #0
    mov w5, #6
    bl gui_fb_draw_text
    cmp w19, #2
    b.ne 1f
    mov x0, #634
    mov x1, #214
    mov x2, #240
    mov x3, #6
    LOAD_U32 w4, COL_LIME
    bl gui_fb_draw_rect
1:
    // SYSTEM @x=922 w=288, accent paper
    mov x0, #922
    mov x1, #150
    adr x2, ui_piv_sys
    LOAD_U32 w12, COL_PAPER
    LOAD_U32 w13, COL_MUTED
    cmp w19, #3
    csel w3, w12, w13, eq
    mov w4, #0
    mov w5, #6
    bl gui_fb_draw_text
    cmp w19, #3
    b.ne 1f
    mov x0, #922
    mov x1, #214
    mov x2, #288
    mov x3, #6
    LOAD_U32 w4, COL_PAPER
    bl gui_fb_draw_rect
1:

    // 3. No hero banner: the start screen is the WP7 tile grid; the brand
    //    lives in the status strip (ui_top_left) and the LK splash.

    // 4. WP7 start-screen tile grid -----------------------------------------
    //    6 columns x 10 rows: 238 px column pitch, 224 px row pitch, 8 px
    //    gutters, 10 px screen margins (physical 1440x2560), grid origin
    //    y=252 below the pivot header band (#125 tranche 3). Accent tiles
    //    carry the apps; flat #1E1E1E cards carry telemetry (#125/#126).

    // Harness live tile (cols 0-3, rows 0-1)
    mov x0, #10
    mov x1, #252
    mov x2, #944
    mov x3, #440
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect

    movz x24, #0x5800, lsl #16
    ldr w9, [x24, #0x00]
    movz w10, #0x4E41
    movk w10, #0x4149, lsl #16
    cmp w9, w10
    b.ne ui_harness_static
    ldr w9, [x24, #0x1C]
    cbz w9, ui_harness_static

    mov x0, #34
    mov x1, #281
    adr x2, ui_llm_live
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #640
    mov x1, #281
    ldr w2, [x24, #0x08]             // shm_tokens_per_s
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_dec

    mov x0, #760
    mov x1, #281
    adr x2, ui_llm_toks
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #34
    mov x1, #345
    add x2, x24, #0xC0               // shm_action
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #34
    mov x1, #448
    add x2, x24, #0x60               // shm_reply
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text
    b ui_harness_done

ui_harness_static:
    mov x0, #34
    mov x1, #281
    adr x2, ui_harness_1
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #34
    mov x1, #345
    adr x2, ui_harness_2
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text
ui_harness_done:
    mov x0, #26
    mov x1, #640
    adr x2, ui_tile_harness
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // A drawer, when open, replaces the rest of the grid.
    adrp x9, g_ui_drawer
    add x9, x9, :lo12:g_ui_drawer
    ldr w9, [x9]
    cbnz w9, ui_drawer_caps

    // Core (cols 4-5, rows 0-1)
    mov x0, #962
    mov x1, #252
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_ORANGE
    mov w5, #0
    LOAD_U32 w6, COL_PAPER
    adr x7, ui_tile_core
    bl ui_tile_icon

    // Phone / Camera / Photos (rows 2-3)
    mov x0, #10
    mov x1, #700
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_ORANGE
    mov w5, #8
    LOAD_U32 w6, COL_PAPER
    adr x7, ui_tile_phone
    bl ui_tile_icon

    mov x0, #486
    mov x1, #700
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_ORANGE
    mov w5, #9
    LOAD_U32 w6, COL_PAPER
    adr x7, ui_tile_camera
    bl ui_tile_icon

    mov x0, #962
    mov x1, #700
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_ORANGE
    mov w5, #10
    LOAD_U32 w6, COL_PAPER
    adr x7, ui_tile_photos
    bl ui_tile_icon

    // IRQ / MEMORY / eMMC (rows 4-5, dark cards)
    mov x0, #10
    mov x1, #1148
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_CARD
    mov w5, #1
    LOAD_U32 w6, COL_SKY
    adr x7, ui_tile_irq
    bl ui_tile_icon

    adrp x9, g_irq_counter
    add x9, x9, :lo12:g_irq_counter
    ldr x2, [x9]
    mov x0, #26
    mov x1, #1325
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #6
    bl gui_fb_draw_dec

    mov x0, #486
    mov x1, #1148
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_CARD
    mov w5, #2
    LOAD_U32 w6, COL_LILAC
    adr x7, ui_tile_memory
    bl ui_tile_icon

    mov x0, #502
    mov x1, #1320
    adr x2, ui_mem_3g
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #7
    bl gui_fb_draw_text

    mov x0, #962
    mov x1, #1148
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_CARD
    mov w5, #3
    LOAD_U32 w6, COL_LIME
    adr x7, ui_tile_emmc
    bl ui_tile_icon

#ifdef PLATFORM_MT6795
    adrp x9, g_mmc_initialized
    add x9, x9, :lo12:g_mmc_initialized
    ldr x2, [x9]
    mov x0, #978
    mov x1, #1314
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #8
    bl gui_fb_draw_dec

    mov x0, #1080
    mov x1, #1390
    adr x2, ui_mmc_init
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
#else
    mov x0, #978
    mov x1, #1336
    adr x2, ui_emmc_qemu
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #5
    bl gui_fb_draw_text
#endif

    // Console (cols 0-3, rows 6-7): live boot log, latest 10 rows.
    mov x0, #10
    mov x1, #1596
    mov x2, #944
    mov x3, #440
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect

    mov x0, #30
    mov x1, #1614
    adr x2, ui_con_hdr
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #30
    mov x1, #1674
    mov w2, #2
    mov w3, #34
    mov w4, #10
    bl ui_draw_console_rows

    // System (cols 4-5, rows 6-9, tall tile)
    mov x0, #962
    mov x1, #1596
    mov x2, #468
    mov x3, #888
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect

    mov x0, #982
    mov x1, #1642
    mov x2, #1
    LOAD_U32 w3, COL_SKY
    mov w4, #3
    LOAD_U32 w5, COL_CARD
    bl gui_fb_draw_icon_scaled

    bl timer_uptime_ms
    mov x10, #1000
    udiv x2, x0, x10
    mov x0, #982
    mov x1, #1754
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #8
    bl gui_fb_draw_dec

    mov x0, #982
    mov x1, #1838
    adr x2, ui_lbl_uptime
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x3, [x9]
    mov x0, #982
    mov x1, #1913
    adr x2, ui_lbl_freq
    bl ui_kv_dec_p

    adrp x9, g_irq_counter
    add x9, x9, :lo12:g_irq_counter
    ldr x3, [x9]
    mov x0, #982
    mov x1, #1960
    adr x2, ui_lbl_irqs
    bl ui_kv_dec_p

    adrp x9, g_tick_counter
    add x9, x9, :lo12:g_tick_counter
    ldr x3, [x9]
    mov x0, #982
    mov x1, #2006
    adr x2, ui_lbl_tick
    bl ui_kv_dec_p

    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr w3, [x9]
    mov x0, #982
    mov x1, #2053
    adr x2, ui_lbl_task
    bl ui_kv_dec_p

    mov x0, #982
    mov x1, #2109
    adr x2, ui_sys_mem
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text

    mov x0, #982
    mov x1, #2146
    adr x2, ui_sys_fb
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text

    mov x0, #982
    mov x1, #2432
    adr x2, ui_tile_system
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // Shell / Settings (rows 8-9)
    mov x0, #10
    mov x1, #2044
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_CARD
    mov w5, #11
    LOAD_U32 w6, COL_LIME
    adr x7, ui_tile_shell
    bl ui_tile_icon

    mov x0, #486
    mov x1, #2044
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_CARD
    mov w5, #12
    LOAD_U32 w6, COL_SKY
    adr x7, ui_tile_settings
    bl ui_tile_icon

ui_home_tiles_done:
    // Draw active focus outline if g_ui_focus_p1 > 0
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    ldr w9, [x9]
    cbz w9, ui_blit_backbuf
    sub w9, w9, #1
    cmp w9, #12
    b.hi ui_blit_backbuf
    adr x10, ui_focus_boxes
    lsl x9, x9, #4                   // 4 * u32 = 16 bytes per box
    add x10, x10, x9
    ldr w0, [x10, #0]
    ldr w1, [x10, #4]
    ldr w2, [x10, #8]
    ldr w3, [x10, #12]
    mov w4, #5
    LOAD_U32 w5, COL_LIME
    bl gui_fb_draw_rect_outline

    // 9. Restore real frontbuffer, blit tear-free backbuffer -> frontbuffer, and flush
ui_blit_backbuf:
    mov x0, x25
    bl gui_fb_set_base               // restore frontbuffer as active base

    mov x0, #0
    bl gui_fb_init                   // x0=front, w2=height, w3=stride
    adrp x10, g_ui_fb_stride
    add x10, x10, :lo12:g_ui_fb_stride
    ldr w10, [x10]
    cmp w3, w10
    b.ne ui_ret_early                // stride_front == stride_back assert
    mul x12, x3, x2                  // total byte size = height * stride
    mov x13, x26                     // src (board backbuffer)
    mov x14, x25                     // dst (frontbuffer)
1:
    cmp x12, #64
    b.lo 2f
    ldp x0, x1, [x13, #0]
    ldp x2, x3, [x13, #16]
    ldp x4, x5, [x13, #32]
    ldp x6, x7, [x13, #48]
    stp x0, x1, [x14, #0]
    stp x2, x3, [x14, #16]
    stp x4, x5, [x14, #32]
    stp x6, x7, [x14, #48]
    add x13, x13, #64
    add x14, x14, #64
    sub x12, x12, #64
    b 1b
2:
    cmp x12, #8
    b.lo 3f
    ldr x0, [x13], #8
    str x0, [x14], #8
    sub x12, x12, #8
    b 2b
3:
    bl gui_fb_flush

ui_ret_early:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ---- Drawer Capabilities View (w9 = 1:CAPTURE, 2:TOOLS, 3:SYSTEM) ---------
ui_drawer_caps:
    mov w19, w9
    LOAD_U32 w20, COL_LILAC
    adr x21, ui_drw_cap
    mov x22, #0                      // cap idx left: SYS.INFO (#142)
    mov x23, #1                      // cap idx right: APP.DEMO (#142)
    cmp w19, #2
    b.ne 1f
    LOAD_U32 w20, COL_LIME
    adr x21, ui_drw_tools
    mov x22, #0                      // SYS.INFO
    mov x23, #1                      // APP.DEMO
    b 2f
1:
    cmp w19, #3
    b.ne 2f
    LOAD_U32 w20, COL_PAPER
    adr x21, ui_drw_sys
    mov x22, #0                      // SYS.INFO
    mov x23, #1                      // APP.DEMO
2:
    // Left drawer card (cols 0-1, rows 2-3): Metro dark card (#125 tranche 2)
    mov x0, #10
    mov x1, #700
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #10
    mov x1, #700
    mov x2, #12
    mov x3, #440
    mov w4, w20                      // accent left bar
    bl gui_fb_draw_rect
    mov x0, #30
    mov x1, #718
    mov x2, x21
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, x22
    bl cap_get
    cbz x0, 3f
    mov x24, x0
    mov x0, #30
    mov x1, #778
    ldr x2, [x24, #0]
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    mov x0, #30
    mov x1, #826
    ldr x2, [x24, #8]
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text
    ldr x3, [x24, #40]
    mov x0, #30
    mov x1, #875
    adr x2, ui_lbl_calls
    bl ui_kv_dec_p
3:
    // Right drawer card (cols 2-3, rows 2-3): Metro dark card (#125 tranche 2)
    mov x0, #486
    mov x1, #700
    mov x2, #468
    mov x3, #440
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #486
    mov x1, #700
    mov x2, #12
    mov x3, #440
    mov w4, w20                      // accent left bar
    bl gui_fb_draw_rect
    mov x0, x23
    bl cap_get
    cbz x0, 4f
    mov x24, x0
    mov x0, #506
    mov x1, #718
    ldr x2, [x24, #0]
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    mov x0, #506
    mov x1, #778
    ldr x2, [x24, #8]
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text
    ldr x3, [x24, #40]
    mov x0, #506
    mov x1, #826
    adr x2, ui_lbl_calls
    bl ui_kv_dec_p
4:
    // Last capability result bar (cols 0-3, rows 4-5)
    mov x0, #10
    mov x1, #1148
    mov x2, #944
    mov x3, #440
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #10
    mov x1, #1148
    mov x2, #944
    mov x3, #440
    mov w4, #3
    mov w5, w20
    bl gui_fb_draw_rect_outline
    mov x0, #30
    mov x1, #1185
    adr x2, ui_cap_last_hdr
    LOAD_U32 w3, COL_LIME
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    bl cap_get_last
    mov x2, x0
    mov x0, #30
    mov x1, #1241
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    b ui_home_tiles_done

// fmt2dec(w0 = 0..99, x1 = dst) -> x1 = dst+2 (no NUL written).
// Two zero-padded decimal digits; clobbers w9-w11. Preserves x19+.
fmt2dec:
    mov w9, #10
    udiv w10, w0, w9
    msub w11, w10, w9, w0
    add w10, w10, #'0'
    strb w10, [x1]
    add w11, w11, #'0'
    strb w11, [x1, #1]
    add x1, x1, #2
    ret

// ---- Screen 10: Clock (#49 PDA apps) -------------------------------------
// Big local time (clock_now_sod, shell.S), TZ offset and alarm lines,
// buttons for TZ-/+ (bands y1000), ALARM-/+ (y1300), ARM toggle (y1600).
// Tap hits: 50 TZ-, 51 TZ+, 52 ALM-, 53 ALM+, 54 ARM. Setting the base
// time itself stays shell-only (`clock set`) for now.
ui_screen_clock:
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #48
    mov x1, #48
    mov x2, #12
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #76
    mov x1, #84
    adr x2, ui_clock_title
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    bl clock_now_sod
    mov x19, x0                      // sod
    mov x9, #3600
    udiv w21, w19, w9                // hh
    mov x9, #60
    udiv x10, x19, x9                // total minutes
    mov w11, #60
    mul w11, w21, w11
    sub w22, w10, w11                // mm
    mov w10, #60
    mul w10, w21, w10
    add w10, w10, w22
    mov w11, #60
    mul w10, w10, w11
    sub w23, w19, w10                // ss

    adrp x20, ui_clock_buf
    add x20, x20, :lo12:ui_clock_buf
    mov w0, w21
    mov x1, x20
    bl fmt2dec
    mov x20, x1
    mov w9, #':'
    strb w9, [x20], #1
    mov w0, w22
    mov x1, x20
    bl fmt2dec
    mov x20, x1
    mov w9, #':'
    strb w9, [x20], #1
    mov w0, w23
    mov x1, x20
    bl fmt2dec
    mov x20, x1
    strb wzr, [x20]
    mov x0, #76
    mov x1, #300
    adrp x2, ui_clock_buf
    add x2, x2, :lo12:ui_clock_buf
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #10
    bl gui_fb_draw_text

    // TZ line: "TZ +HH:MM" in ui_clock_tzbuf.
    adrp x20, ui_clock_tzbuf
    add x20, x20, :lo12:ui_clock_tzbuf
    mov w9, #'T'
    strb w9, [x20], #1
    mov w9, #'Z'
    strb w9, [x20], #1
    mov w9, #' '
    strb w9, [x20], #1
    adrp x9, g_clock_tz_min
    add x9, x9, :lo12:g_clock_tz_min
    ldr x9, [x9]
    cmp x9, #0
    b.ge 1f
    mov w10, #'-'
    b 2f
1:
    mov w10, #'+'
2:
    strb w10, [x20], #1
    cmp x9, #0
    b.ge 3f
    neg x9, x9
3:
    mov x10, #60
    udiv x11, x9, x10                // tz hh
    msub x12, x11, x10, x9           // tz mm
    mov w0, w11
    mov x1, x20
    bl fmt2dec
    mov x20, x1
    mov w9, #':'
    strb w9, [x20], #1
    mov w0, w12
    mov x1, x20
    bl fmt2dec
    mov x20, x1
    strb wzr, [x20]
    mov x0, #76
    mov x1, #560
    adrp x2, ui_clock_tzbuf
    add x2, x2, :lo12:ui_clock_tzbuf
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // Alarm line: label + HH:MM + ARMED/OFF state.
    mov x0, #76
    mov x1, #700
    adr x2, ui_clock_alarm_lbl
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    adrp x9, g_clock_alarm_sod
    add x9, x9, :lo12:g_clock_alarm_sod
    ldr x19, [x9]                    // alarm sod
    mov x10, #3600
    udiv x11, x19, x10               // ahh
    adrp x20, ui_clock_buf
    add x20, x20, :lo12:ui_clock_buf
    mov w0, w11
    mov x1, x20
    bl fmt2dec
    mov x20, x1
    mov w9, #':'
    strb w9, [x20], #1
    mov x10, #60
    udiv x11, x19, x10               // total minutes
    mov x12, #3600
    udiv x13, x19, x12               // ahh again
    mov x14, #60
    mul x13, x13, x14
    sub x11, x11, x13                // amm = total_min - ahh*60
    mov w0, w11
    mov x1, x20
    bl fmt2dec
    mov x20, x1
    strb wzr, [x20]
    mov x0, #300
    mov x1, #700
    adrp x2, ui_clock_buf
    add x2, x2, :lo12:ui_clock_buf
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    adrp x9, g_clock_alarm_armed
    add x9, x9, :lo12:g_clock_alarm_armed
    ldr x9, [x9]
    mov x0, #560
    mov x1, #700
    cbnz x9, 4f
    adr x2, ui_clock_off
    LOAD_U32 w3, COL_MUTED
    b 5f
4:
    adr x2, ui_clock_armed
    LOAD_U32 w3, COL_ORANGE
5:
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // Buttons: TZ row (y1000), ALARM row (y1300), ARM row (y1600).
    mov x0, #48
    mov x1, #1000
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #720
    mov x1, #1000
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #80
    mov x1, #1044
    adr x2, ui_clk_tzm
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    mov x0, #752
    mov x1, #1044
    adr x2, ui_clk_tzp
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    mov x0, #48
    mov x1, #1300
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #720
    mov x1, #1300
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #80
    mov x1, #1344
    adr x2, ui_clk_almm
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    mov x0, #752
    mov x1, #1344
    adr x2, ui_clk_almp
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    adrp x9, g_clock_alarm_armed
    add x9, x9, :lo12:g_clock_alarm_armed
    ldr x9, [x9]
    mov x0, #48
    mov x1, #1600
    mov x2, #1344
    mov x3, #140
    cbnz x9, 6f
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #80
    mov x1, #1644
    adr x2, ui_clock_arm
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    b 7f
6:
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #80
    mov x1, #1644
    adr x2, ui_clock_disarm
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
7:
    mov x0, #76
    mov x1, #1900
    adr x2, ui_clock_hint
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    b ui_blit_backbuf

// tap_clock: bands TZ [1000,1140) ALM [1300,1440) ARM [1600,1740), x<720 = minus.
tap_clock:
    cmp x20, #1000
    b.lo tap_miss
    cmp x20, #1140
    b.lo tc_tz
    cmp x20, #1300
    b.lo tap_miss
    cmp x20, #1440
    b.lo tc_alm
    cmp x20, #1600
    b.lo tap_miss
    cmp x20, #1740
    b.hs tap_miss
    // ARM toggle
    adrp x9, g_clock_alarm_armed
    add x9, x9, :lo12:g_clock_alarm_armed
    ldr x10, [x9]
    eor x10, x10, #1
    str x10, [x9]
    cbz x10, tc_done54
    adrp x9, g_clock_prev_valid
    add x9, x9, :lo12:g_clock_prev_valid
    str wzr, [x9]                    // arming: resample (no instant fire)
    b tc_done54
tc_tz:
    cmp x19, #720
    b.lo tc_tz_minus
    adrp x11, g_clock_tz_min
    add x11, x11, :lo12:g_clock_tz_min
    ldr x9, [x11]
    add x9, x9, #60
    mov x10, #840
    cmp x9, x10
    csel x9, x9, x10, le
    str x9, [x11]
    mov w21, #51
    b tc_tz_inv
tc_tz_minus:
    adrp x11, g_clock_tz_min
    add x11, x11, :lo12:g_clock_tz_min
    ldr x9, [x11]
    sub x9, x9, #60
    mov x10, #840
    neg x10, x10
    cmp x9, x10
    csel x9, x10, x9, lt
    str x9, [x11]
    mov w21, #50
tc_tz_inv:
    adrp x9, g_clock_prev_valid
    add x9, x9, :lo12:g_clock_prev_valid
    str wzr, [x9]                    // tz jump: resample alarm checker
    b tc_done
tc_alm:
    cmp x19, #720
    b.lo tc_alm_minus
    adrp x11, g_clock_alarm_sod
    add x11, x11, :lo12:g_clock_alarm_sod
    ldr x9, [x11]
    add x9, x9, #3600
    movz x10, #0x5180
    movk x10, #1, lsl #16            // 86400
    cmp x9, x10
    b.lo tc_alm_store_p
    sub x9, x9, x10
tc_alm_store_p:
    str x9, [x11]
    mov w21, #53
    b tc_done
tc_alm_minus:
    adrp x11, g_clock_alarm_sod
    add x11, x11, :lo12:g_clock_alarm_sod
    ldr x9, [x11]
    sub x9, x9, #3600
    cmp x9, #0
    b.ge tc_alm_store_m
    movz x10, #0x5180
    movk x10, #1, lsl #16            // 86400
    add x9, x9, x10
tc_alm_store_m:
    str x9, [x11]
    mov w21, #52
    b tc_done
tc_done54:
    mov w21, #54
tc_done:
    bl fb_ui_render
    mov x0, x21
    b tap_done

// ---- Screen 11: Settings (#49: brightness + volume) ----------------------
// Brightness buttons drive pwm_set_level (hal/pwm_hal.S); volume is
// stored (persisted with the notes block) until the audio driver
// lands -- the hint line says so on-screen. Hits: 60 BRIGHT-, 61 BRIGHT+,
// 62 VOL-, 63 VOL+. Bands: bright y[1000,1140), vol y[1300,1440), x<720 = minus.
ui_screen_settings:
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #48
    mov x1, #48
    mov x2, #12
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #76
    mov x1, #84
    adr x2, ui_set_title
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // BRIGHTNESS label + percent value.
    mov x0, #76
    mov x1, #300
    adr x2, ui_set_bright
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    adrp x9, g_settings_bright
    add x9, x9, :lo12:g_settings_bright
    ldr x9, [x9]
    adr x10, ui_bright_levels
    ldr w10, [x10, x9, lsl #2]         // level 0..1023
    mov w11, #100
    mul w10, w10, w11
    mov w11, #1023
    udiv w10, w10, w11                 // percent
    mov x0, #560
    mov x1, #290
    mov x2, x10
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #6
    bl gui_fb_draw_dec

    // VOLUME label + value.
    mov x0, #76
    mov x1, #700
    adr x2, ui_set_vol
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    adrp x9, g_settings_volume
    add x9, x9, :lo12:g_settings_volume
    ldr x9, [x9]
    mov x0, #560
    mov x1, #690
    mov x2, x9
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #6
    bl gui_fb_draw_dec

    // Brightness buttons.
    mov x0, #48
    mov x1, #1000
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #720
    mov x1, #1000
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #80
    mov x1, #1044
    adr x2, ui_set_bm
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    mov x0, #752
    mov x1, #1044
    adr x2, ui_set_bp
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // Volume buttons.
    mov x0, #48
    mov x1, #1300
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #720
    mov x1, #1300
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #80
    mov x1, #1344
    adr x2, ui_set_vm
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    mov x0, #752
    mov x1, #1344
    adr x2, ui_set_vp
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    mov x0, #76
    mov x1, #1900
    adr x2, ui_set_hint
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    b ui_blit_backbuf

tap_settings:
    cmp x20, #1000
    b.lo tap_miss
    cmp x20, #1140
    b.lo ts_bright
    cmp x20, #1300
    b.lo tap_miss
    cmp x20, #1440
    b.lo ts_vol
    b tap_miss
ts_bright:
    adrp x11, g_settings_bright
    add x11, x11, :lo12:g_settings_bright
    ldr x9, [x11]
    cmp x19, #720
    b.lo ts_b_minus
    add x9, x9, #1
    mov x10, #8
    cmp x9, x10
    csel x9, x9, x10, le
    mov w21, #61
    b ts_b_apply
ts_b_minus:
    sub x9, x9, #1
    cmp x9, #0
    csel x9, xzr, x9, lt
    mov w21, #60
ts_b_apply:
    str x9, [x11]
    adr x10, ui_bright_levels
    ldr w0, [x10, x9, lsl #2]          // level for new idx
    bl pwm_set_level
    bl notes_save
    b ts_done
ts_vol:
    adrp x11, g_settings_volume
    add x11, x11, :lo12:g_settings_volume
    ldr x9, [x11]
    cmp x19, #720
    b.lo ts_v_minus
    add x9, x9, #1
    mov x10, #15
    cmp x9, x10
    csel x9, x9, x10, le
    mov w21, #63
    b ts_v_apply
ts_v_minus:
    sub x9, x9, #1
    cmp x9, #0
    csel x9, xzr, x9, lt
    mov w21, #62
ts_v_apply:
    str x9, [x11]
    bl notes_save
ts_done:
    bl fb_ui_render
    mov x0, x21
    b tap_done

// ---- Screen 1: Lock Screen (Metro, #125 tranche 2) -----------------------
ui_screen_lock:
    // Ink ground, huge PAPER typography; accent only in the "push up" pill
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear
    mov x0, #64
    mov x1, #48
    adr x2, ui_top_left
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    // Live numerals from the wall clock (was static "12"/"09").
    bl clock_now_sod
    mov x19, x0
    mov x9, #3600
    udiv w0, w19, w9                 // hour
    adrp x1, ui_lock_hr_buf
    add x1, x1, :lo12:ui_lock_hr_buf
    bl fmt2dec
    mov w9, wzr
    strb w9, [x1]
    mov x9, #60
    udiv x10, x19, x9                // total minutes
    mov x11, #60
    udiv x12, x10, x11               // total hours
    msub x10, x12, x11, x10          // minutes = total - hh*60
    mov w0, w10
    adrp x1, ui_lock_min_buf
    add x1, x1, :lo12:ui_lock_min_buf
    bl fmt2dec
    mov w9, wzr
    strb w9, [x1]

    mov x0, #48
    mov x1, #220
    adrp x2, ui_lock_hr_buf
    add x2, x2, :lo12:ui_lock_hr_buf
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #22
    bl gui_fb_draw_text

    mov x0, #420
    mov x1, #980
    adrp x2, ui_lock_min_buf
    add x2, x2, :lo12:ui_lock_min_buf
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #22
    bl gui_fb_draw_text
    mov x0, #64
    mov x1, #1540
    adr x2, ui_llm_live
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #64
    mov x1, #1760
    adr x2, ui_lock_date
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #5
    bl gui_fb_draw_text
    mov x0, #64
    mov x1, #1900
    adr x2, ui_lock_n1
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    mov x0, #64
    mov x1, #1960
    adr x2, ui_lock_n2
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    mov x0, #64
    mov x1, #2320
    mov x2, #1312
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #190
    mov x1, #2360
    adr x2, ui_lock_open
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    b ui_blit_backbuf

// ---- Screen 2: Full Harness Workspace (docs/gui-spec.md) ----------------
ui_screen_harness:
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #48
    mov x1, #48
    mov x2, #12
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #76
    mov x1, #84
    adr x2, ui_hws_title
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // Action Execution Card (Metro dark card, #125 tranche 2)
    mov x0, #48
    mov x1, #200
    mov x2, #1344
    mov x3, #520
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    movz x24, #0x5800, lsl #16
    mov x0, #80
    mov x1, #240
    adr x2, ui_hws_prm
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    mov x0, #280
    mov x1, #240
    add x2, x24, #0x20               // SHM_PROMPT
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #80
    mov x1, #320
    add x2, x24, #0x60               // SHM_REPLY
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    bl cap_get_last
    mov x2, x0
    mov x0, #80
    mov x1, #420
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    // Quick Action Chips: Metro dark cards, accent-coloured labels (#125 tranche 2)
    mov x0, #48
    mov x1, #780
    mov x2, #312
    mov x3, #120
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #80
    mov x1, #824
    adr x2, ui_hws_k1
    LOAD_U32 w3, COL_LIME
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #388
    mov x1, #780
    mov x2, #312
    mov x3, #120
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #420
    mov x1, #824
    adr x2, ui_hws_k2
    LOAD_U32 w3, COL_LILAC
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #728
    mov x1, #780
    mov x2, #312
    mov x3, #120
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #760
    mov x1, #824
    adr x2, ui_hws_k3
    LOAD_U32 w3, COL_SKY
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #1068
    mov x1, #780
    mov x2, #324
    mov x3, #120
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #1100
    mov x1, #824
    adr x2, ui_hws_k4
    LOAD_U32 w3, COL_ORANGE
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    b ui_blit_backbuf

// ui_draw_console_rows(x0 = base_x, x1 = base_y, w2 = scale, w3 = row_step)
// Shared renderer for Dashboard console box and Fullscreen console (#42).
ui_draw_console_rows:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x23, x0                      // base_x
    mov x24, x1                      // base_y
    mov w27, w2                      // scale
    mov w28, w3                      // row_step
    mov w26, w4                      // max rows (0 = all)

    adrp x9, g_con_head
    add x9, x9, :lo12:g_con_head
    ldr w19, [x9]                    // head
    adrp x9, g_con_count
    add x9, x9, :lo12:g_con_count
    ldr w20, [x9]                    // count
    cmp w20, #CON_ROWS
    b.ls 1f
    mov w20, #CON_ROWS
1:
    cbz w26, 9f                      // no cap requested
    cmp w20, w26
    b.ls 9f                          // fewer rows than the cap
    sub w9, w20, w26
    add w19, w19, w9                 // show the newest rows
    cmp w19, #CON_ROWS
    b.lo 8f
    sub w19, w19, #CON_ROWS
8:
    mov w20, w26
9:
    mov w21, #0                      // i = 0
    adrp x22, g_con_buf
    add x22, x22, :lo12:g_con_buf
    adrp x25, g_con_row_col
    add x25, x25, :lo12:g_con_row_col
2:
    cmp w21, w20
    b.hs 4f
    add w9, w19, w21
    cmp w9, #CON_ROWS
    b.lo 3f
    sub w9, w9, #CON_ROWS
3:
    lsl x10, x9, #6
    add x2, x22, x10                 // line string ptr
    ldr w3, [x25, x9, lsl #2]        // ANSI row color or 0
    cbnz w3, 35f
    LOAD_U32 w3, COL_PAPER
35:
    mov x0, x23
    mul w10, w21, w28
    add x1, x24, x10
    mov w4, #0
    mov w5, w27
    bl gui_fb_draw_text
    add w21, w21, #1
    b 2b
4:
    // Draw visible lime cursor block on current active line
    cbz w20, 5f
    adrp x9, g_con_col
    add x9, x9, :lo12:g_con_col
    ldr w10, [x9]
    cmp w10, #CON_COLS
    b.ls 45f
    mov w10, #CON_COLS
45:
    lsl w11, w27, #3                 // char_w = 8 * scale
    mul w10, w10, w11
    add x0, x23, x10                 // cursor x
    sub w12, w20, #1
    mul w12, w12, w28
    add x1, x24, x12                 // cursor y
    mov w2, w11
    mov w3, w11
    LOAD_U32 w4, COL_LIME
    bl gui_fb_draw_rect
5:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ---- Screen 3: Full-Screen Framebuffer Console (#42) --------------------
ui_screen_console:
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #96
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #76
    mov x1, #80
    adr x2, ui_fcon_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    mov x0, #48
    mov x1, #164
    mov x2, #1344
    mov x3, #2240
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #48
    mov x1, #164
    mov x2, #1344
    mov x3, #2240
    mov w4, #3
    LOAD_U32 w5, COL_PAPER
    bl gui_fb_draw_rect_outline

    mov x0, #76
    mov x1, #200
    mov w2, #3
    mov w3, #72
    mov w4, #0
    bl ui_draw_console_rows

    mov x0, #48
    mov x1, #2436
    mov x2, #1344
    mov x3, #76
    LOAD_U32 w4, COL_LIME
    bl gui_fb_draw_rect
    mov x0, #76
    mov x1, #2462
    adr x2, ui_fcon_foot
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    b ui_blit_backbuf

// ---- Screen 4: Toolkit Demo (#56) ----------------------------------------
// Small worked example for docs/toolkit.md: a whole screen composed only
// from the gui_fb_* bridge primitives (clear/rect/outline/text/dec/hex)
// plus the ui_tile_icon/ui_kv_*_p composition helpers. No direct MMIO.
ui_screen_demo:
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear

    // Title bar: dark card + orange accent bar + PAPER title
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #48
    mov x1, #48
    mov x2, #12
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #76
    mov x1, #84
    adr x2, ui_demo_title
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // Panel: dark card with a PAPER outline (rect + rect_outline)
    mov x0, #48
    mov x1, #200
    mov x2, #1344
    mov x3, #900
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #48
    mov x1, #200
    mov x2, #1344
    mov x3, #900
    mov w4, #3
    LOAD_U32 w5, COL_PAPER
    bl gui_fb_draw_rect_outline

    // Accent button: orange fill + INK label
    mov x0, #80
    mov x1, #260
    mov x2, #600
    mov x3, #140
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #104
    mov x1, #308
    adr x2, ui_demo_btn1
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    // Dark button: INK fill + PAPER outline + PAPER label
    mov x0, #712
    mov x1, #260
    mov x2, #600
    mov x3, #140
    LOAD_U32 w4, COL_INK
    bl gui_fb_draw_rect
    mov x0, #712
    mov x1, #260
    mov x2, #600
    mov x3, #140
    mov w4, #3
    LOAD_U32 w5, COL_PAPER
    bl gui_fb_draw_rect_outline
    mov x0, #736
    mov x1, #308
    adr x2, ui_demo_btn2
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    // Demo tile: ui_tile_icon composition (fill + icon + label)
    mov x0, #80
    mov x1, #440
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_INK
    mov w5, #1
    LOAD_U32 w6, COL_SKY
    adr x7, ui_demo_tile
    bl ui_tile_icon

    // Key/value lines: live focus id (raw stored, 0=none) and fb base hex
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    ldr w3, [x9]
    mov x0, #580
    mov x1, #470
    adr x2, ui_demo_focus
    bl ui_kv_dec_p

    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x3, [x9]
    mov x0, #580
    mov x1, #540
    adr x2, ui_demo_base
    mov w4, #8
    bl ui_kv_hex_p

    mov x0, #48
    mov x1, #1140
    adr x2, ui_demo_foot
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    b ui_blit_backbuf

// ---- Screen 7: Notes (#49 PDA apps) --------------------------------------
// 4 note slots (32 bytes each in g_notes_buf, set via shell `note`).
// Tap a slot band to focus it (accent bar). Render loops may use
// x19-x24 (fb_ui_render restores them; x25/x26 belong to the blit).
ui_screen_notes:
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #48
    mov x1, #48
    mov x2, #12
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #76
    mov x1, #84
    adr x2, ui_notes_title
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    adrp x24, g_notes_buf
    add x24, x24, :lo12:g_notes_buf
    adrp x22, g_note_focus
    add x22, x22, :lo12:g_note_focus
    ldr w22, [x22]                   // focus slot
    mov w19, #0                      // i
notes_loop:
    cmp w19, #4
    b.hs notes_done
    mov x20, #160
    mul x20, x19, x20
    add x20, x20, #200               // y = 200 + i*160
    mov x0, #48
    mov x1, x20
    mov x2, #1344
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    cmp w19, w22
    b.ne notes_nobar
    mov x0, #48
    mov x1, x20
    mov x2, #12
    mov x3, #140
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
notes_nobar:
    mov x0, #80
    add x1, x20, #18
    mov x2, x19
    add x2, x2, #1
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_dec               // slot number
    mov x9, #32
    mul x9, x19, x9
    add x2, x24, x9                  // slot text ptr
    ldrb w10, [x2]
    mov x0, #180
    add x1, x20, #44
    cbnz w10, notes_text
    adr x2, ui_notes_empty
    LOAD_U32 w3, COL_MUTED
    b notes_draw
notes_text:
    LOAD_U32 w3, COL_PAPER
notes_draw:
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    add w19, w19, #1
    b notes_loop
notes_done:
    b ui_blit_backbuf

// ---- Screen 8: Calculator (#49 PDA apps) -----------------------------------
// Tap keypad (grid in tap_calc). State in g_calc_* (.bss section head).
ui_screen_calc:
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #48
    mov x1, #48
    mov x2, #12
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #76
    mov x1, #84
    adr x2, ui_calc_title
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // Display card: value = fresh ? acc : entry (signed)
    mov x0, #48
    mov x1, #200
    mov x2, #1344
    mov x3, #200
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    adrp x9, g_calc_fresh
    add x9, x9, :lo12:g_calc_fresh
    ldr w9, [x9]
    adrp x10, g_calc_entry
    add x10, x10, :lo12:g_calc_entry
    adrp x11, g_calc_acc
    add x11, x11, :lo12:g_calc_acc
    ldr w12, [x10]
    ldr w13, [x11]
    cbz w9, calc_disp_entry
    mov w12, w13
calc_disp_entry:
    mov w19, w12                     // display value (signed)
    mov w20, #80                     // text x
    cmp w19, #0
    b.ge calc_disp_num
    mov x0, #80
    mov x1, #260
    adr x2, ui_calc_minus
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #5
    bl gui_fb_draw_text
    mov w20, #124
    neg w19, w19
calc_disp_num:
    mov x0, x20
    mov x1, #260
    mov x2, x19
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #5
    bl gui_fb_draw_dec
    // Pending-op glyph at the right of the display card
    adrp x11, g_calc_op
    add x11, x11, :lo12:g_calc_op
    ldr w11, [x11]
    cbz w11, calc_disp_done
    cmp w11, #1
    b.eq calc_op_plus
    cmp w11, #2
    b.eq calc_op_minus
    cmp w11, #3
    b.eq calc_op_mul
    adr x2, ui_calc_div
    b calc_op_draw
calc_op_plus:
    adr x2, ui_calc_plus
    b calc_op_draw
calc_op_minus:
    adr x2, ui_calc_minus
    b calc_op_draw
calc_op_mul:
    adr x2, ui_calc_mul
calc_op_draw:
    mov x0, #1200
    mov x1, #260
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
calc_disp_done:
    // Key grid: idx 0..15, origin (48,480), pitch (340,180), tile 312x160
    mov w19, #0
calc_key_loop:
    cmp w19, #16
    b.hs calc_keys_done
    mov x9, #4
    udiv x20, x19, x9                // row
    msub x9, x19, x20, x9
    mov x21, x9                      // col
    mov x22, #340
    mul x22, x21, x22
    add x22, x22, #48                // x
    mov x23, #180
    mul x23, x20, x23
    add x23, x23, #480               // y
    mov x0, x22
    mov x1, x23
    mov x2, #312
    mov x3, #160
    adr x9, calc_keymap
    ldrb w10, [x9, x19]              // key code
    cmp w10, #15
    b.eq calc_key_orange
    cmp w10, #14
    b.eq calc_key_orange
    LOAD_U32 w4, COL_CARD
    b calc_key_fill
calc_key_orange:
    LOAD_U32 w4, COL_ORANGE
calc_key_fill:
    bl gui_fb_draw_rect
    adr x9, calc_labels
    ldr x2, [x9, x19, lsl #3]        // label ptr
    add x0, x22, #140
    add x1, x23, #56
    cmp w10, #14
    b.eq calc_key_darklbl
    cmp w10, #15
    b.eq calc_key_darklbl
    cmp w10, #10
    b.lo calc_key_paperlbl
    LOAD_U32 w3, COL_ORANGE          // operator keys: accent label
    b calc_key_draw
calc_key_paperlbl:
    LOAD_U32 w3, COL_PAPER
    b calc_key_draw
calc_key_darklbl:
    LOAD_U32 w3, COL_INK
calc_key_draw:
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    add w19, w19, #1
    b calc_key_loop
calc_keys_done:
    b ui_blit_backbuf

// ---- Screen 9: Files (#49 PDA apps) ----------------------------------------
// Partition list from the GPT globals (parsed at boot by the stage-2
// loader; invalid on QEMU/no-MMC, which renders the placeholder card).
ui_screen_files:
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #48
    mov x1, #48
    mov x2, #12
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #76
    mov x1, #84
    adr x2, ui_files_title
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    adrp x9, g_gpt_valid
    add x9, x9, :lo12:g_gpt_valid
    ldr w9, [x9]
    adrp x10, g_gpt_part_count
    add x10, x10, :lo12:g_gpt_part_count
    ldr w10, [x10]
    adrp x11, g_files_count
    add x11, x11, :lo12:g_files_count
    cbz w9, files_invalid
    str w10, [x11]
    cbz w10, files_invalid
    mov w19, #0                      // i
    mov w20, w10
    cmp w20, #8
    b.ls files_cap
    mov w20, #8
files_cap:
    adrp x22, g_gpt_array_buf
    add x22, x22, :lo12:g_gpt_array_buf
    sub sp, sp, #48                  // name scratch (UTF16 -> ASCII)
    mov x23, sp
files_loop:
    cmp w19, w20
    b.hs files_rows_done
    mov x9, #128
    mul x9, x19, x9
    add x9, x22, x9                  // entry ptr
    add x12, x9, #56                 // name (UTF-16LE, 36 units)
    mov w10, #0                      // j
files_conv:
    cmp w10, #12
    b.hs files_conv_done
    ldrh w11, [x12, x10, lsl #1]
    cbz w11, files_conv_done
    cmp w11, #128
    b.lo files_conv_ok
    mov w11, #'?'
files_conv_ok:
    strb w11, [x23, x10]
    add w10, w10, #1
    b files_conv
files_conv_done:
    strb wzr, [x23, x10]
    mov x9, #90
    mul x24, x19, x9
    add x24, x24, #220               // row y
    mov x0, #48
    mov x1, x24
    mov x2, #1344
    mov x3, #80
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #80
    add x1, x24, #20
    mov x2, x23
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_text
    mov x9, #128
    mul x9, x19, x9
    add x9, x22, x9
    ldr x2, [x9, #32]                // first LBA
    mov x0, #700
    add x1, x24, #20
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #2
    bl gui_fb_draw_dec
    add w19, w19, #1
    b files_loop
files_rows_done:
    add sp, sp, #48
    b ui_blit_backbuf
files_invalid:
    str wzr, [x11]
    mov x0, #48
    mov x1, #200
    mov x2, #1344
    mov x3, #200
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #80
    mov x1, #260
    adr x2, ui_files_none
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    b ui_blit_backbuf

// ---- Screen 5: START — clean-blue Metro HOME (#138, under #125) --------
// Additive sibling of screen 0: cool-white canvas, blue live tiles (AINA +
// Phone/Messages/People), white app cards, hairline status rule. No debug
// content (no console, counters, build string). The screen-0 Diagnostics
// path above is untouched. Grid metrics match Diagnostics (10px margin,
// 238px column pitch, 240px row pitch) so hit-testing is shared.
ui_screen_start:
    LOAD_U32 w0, COL_HOME_BG
    bl gui_fb_clear

    // Status strip (#125 tranche 4): wordmark left; live HH:MM clock and
    // battery outline+fill right (WP7 status bar). Hairline rule at
    // y=82..84, no accent fill.
    mov x0, #48
    mov x1, #28
    adr x2, ui_home_wordmark
    LOAD_U32 w3, COL_HOME_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    // Live HH:MM from clock_now_sod (was declarative "--:--").
    bl clock_now_sod
    mov x19, x0
    mov x9, #3600
    udiv w21, w19, w9                 // hh
    mov x9, #60
    udiv x10, x19, x9                 // total minutes
    mov w11, #60
    msub w22, w21, w11, w10           // mm = total - hh*60
    adrp x20, ui_clock_buf
    add x20, x20, :lo12:ui_clock_buf
    mov w0, w21
    mov x1, x20
    bl fmt2dec
    mov x20, x1
    mov w9, #':'
    strb w9, [x20], #1
    mov w0, w22
    mov x1, x20
    bl fmt2dec
    mov x20, x1
    strb wzr, [x20]
    mov x0, #1156
    mov x1, #30
    adrp x2, ui_clock_buf
    add x2, x2, :lo12:ui_clock_buf
    LOAD_U32 w3, COL_HOME_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    // Battery outline + level fill (interior x+2, w=20, y+9, h=10).
    mov x0, #1352
    mov x1, #26
    mov x2, #6                      // battery outline glyph
    LOAD_U32 w3, COL_HOME_MUTED
    bl gui_fb_draw_icon
    bl battery_mv
    cmp x0, #0
    b.lt hs_batt_done               // unknown level: outline only
    bl battery_pct                  // w0 = 0..100
    cmp w0, #100
    b.ls 1f
    mov w0, #100
1:
    mov x9, #20
    mul x10, x0, x9
    mov x9, #100
    udiv x10, x10, x9               // fill w = pct*20/100
    cbz x10, hs_batt_done
    mov x0, #1354
    mov x1, #35
    mov x2, x10
    mov x3, #10
    LOAD_U32 w4, COL_HOME_MUTED
    bl gui_fb_draw_rect
hs_batt_done:
    mov x0, #0
    mov x1, #82
    adrp x2, g_ui_fb_width
    add x2, x2, :lo12:g_ui_fb_width
    ldr w2, [x2]
    mov x3, #3
    LOAD_U32 w4, COL_HAIRLINE
    bl gui_fb_draw_rect

    // AINA live tile (cols 0-3, rows 0-1): blue anchor tile. Secondary
    // line is the live assistant action when the LLM SHM is up, else the
    // static invitation — never mailbox addresses or tok/s.
    mov x0, #10
    mov x1, #100
    mov x2, #944
    mov x3, #472
    LOAD_U32 w4, COL_BLUE
    bl gui_fb_draw_rect
    mov x0, #34
    mov x1, #132
    adr x2, ui_home_aina_t
    LOAD_U32 w3, COL_HOME_CARD
    mov w4, #0
    mov w5, #6
    bl gui_fb_draw_text
    movz x24, #0x5800, lsl #16
    ldr w9, [x24, #0x00]
    movz w10, #0x4E41
    movk w10, #0x4149, lsl #16
    cmp w9, w10
    b.ne hs_ask
    ldr w9, [x24, #0x1C]
    cbz w9, hs_ask
    mov x0, #34
    mov x1, #260
    add x2, x24, #0xC0               // shm_action (user-facing line only)
    LOAD_U32 w3, COL_HOME_CARD
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    b hs_aina_done
hs_ask:
    mov x0, #34
    mov x1, #260
    adr x2, ui_home_ask
    LOAD_U32 w3, COL_HOME_CARD
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
hs_aina_done:

    // All apps (cols 4-5, rows 0-1): white card, capability stub for now
    mov x0, #962
    mov x1, #100
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_HOME_CARD
    mov w5, #0
    LOAD_U32 w6, COL_BLUE
    adr x7, ui_home_allapps
    LOAD_U32 w8, COL_HOME_INK
    bl ui_tile_app

    // Phone / Messages / People (rows 2-3): blue live tiles
    mov x0, #10
    mov x1, #580
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_BLUE
    mov w5, #8
    LOAD_U32 w6, COL_HOME_CARD
    adr x7, ui_home_phone
    LOAD_U32 w8, COL_HOME_CARD
    bl ui_tile_app

    mov x0, #486
    mov x1, #580
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_BLUE
    mov w5, #-1
    LOAD_U32 w6, COL_HOME_CARD
    adr x7, ui_home_messages
    LOAD_U32 w8, COL_HOME_CARD
    bl ui_tile_app

    mov x0, #962
    mov x1, #580
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_BLUE
    mov w5, #-1
    LOAD_U32 w6, COL_HOME_CARD
    adr x7, ui_home_people
    LOAD_U32 w8, COL_HOME_CARD
    bl ui_tile_app
    // Camera / Photos / Music (rows 4-5): white cards
    mov x0, #10
    mov x1, #1060
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_HOME_CARD
    mov w5, #9
    LOAD_U32 w6, COL_BLUE
    adr x7, ui_home_camera
    LOAD_U32 w8, COL_HOME_INK
    bl ui_tile_app

    mov x0, #486
    mov x1, #1060
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_HOME_CARD
    mov w5, #10
    LOAD_U32 w6, COL_BLUE
    adr x7, ui_home_photos
    LOAD_U32 w8, COL_HOME_INK
    bl ui_tile_app

    mov x0, #962
    mov x1, #1060
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_HOME_CARD
    mov w5, #-1
    LOAD_U32 w6, COL_BLUE
    adr x7, ui_home_music
    LOAD_U32 w8, COL_HOME_INK
    bl ui_tile_app

    // Browser / Mail / Calendar (rows 6-7): white cards
    mov x0, #10
    mov x1, #1540
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_HOME_CARD
    mov w5, #-1
    LOAD_U32 w6, COL_BLUE
    adr x7, ui_home_browser
    LOAD_U32 w8, COL_HOME_INK
    bl ui_tile_app

    mov x0, #486
    mov x1, #1540
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_HOME_CARD
    mov w5, #-1
    LOAD_U32 w6, COL_BLUE
    adr x7, ui_home_mail
    LOAD_U32 w8, COL_HOME_INK
    bl ui_tile_app

    mov x0, #962
    mov x1, #1540
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_HOME_CARD
    mov w5, #-1
    LOAD_U32 w6, COL_BLUE
    adr x7, ui_home_calendar
    LOAD_U32 w8, COL_HOME_INK
    bl ui_tile_app

    // Maps / Weather / Settings (rows 8-9): white cards
    mov x0, #10
    mov x1, #2020
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_HOME_CARD
    mov w5, #-1
    LOAD_U32 w6, COL_BLUE
    adr x7, ui_home_maps
    LOAD_U32 w8, COL_HOME_INK
    bl ui_tile_app

    mov x0, #486
    mov x1, #2020
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_HOME_CARD
    mov w5, #-1
    LOAD_U32 w6, COL_BLUE
    adr x7, ui_home_weather
    LOAD_U32 w8, COL_HOME_INK
    bl ui_tile_app

    mov x0, #962
    mov x1, #2020
    mov x2, #468
    mov x3, #472
    LOAD_U32 w4, COL_HOME_CARD
    mov w5, #12
    LOAD_U32 w6, COL_BLUE
    adr x7, ui_home_settings
    LOAD_U32 w8, COL_HOME_INK
    bl ui_tile_app

    // HOME keypad-focus outline (blue deep, drawn only on screen 5)
    adrp x9, g_home_focus_set
    add x9, x9, :lo12:g_home_focus_set
    ldr w9, [x9]
    cbz w9, hs_blit
    adrp x9, g_home_focus
    add x9, x9, :lo12:g_home_focus
    ldr w9, [x9]
    cmp w9, #13
    b.hi hs_blit
    adr x10, ui_home_boxes
    lsl x9, x9, #4
    add x10, x10, x9
    ldr w0, [x10, #0]
    ldr w1, [x10, #4]
    ldr w2, [x10, #8]
    ldr w3, [x10, #12]
    mov w4, #5
    LOAD_U32 w5, COL_BLUE_DEEP
    bl gui_fb_draw_rect_outline
hs_blit:
    b ui_blit_backbuf

// Screen 6: Lumen HOME (gui/logic/home_screen.S, Phase 3). Trampoline so the
// renderer's saved x25 (front) / x26 (back) survive into ui_blit_backbuf.
ui_screen_home_tramp:
    bl home_render_lumen
    b ui_blit_backbuf

// ---- Screen 11: Settings (#49: brightness + volume) ----------------------
// Brightness buttons drive pwm_set_level (hal/pwm_hal.S); volume is
// stored (persisted with the notes block) until the audio driver
// lands -- the hint line says so on-screen. Hits: 60 BRIGHT-, 61 BRIGHT+,
// 62 VOL-, 63 VOL+. Bands: bright y[1000,1140), vol y[1300,1440), x<720 = minus.
ui_screen_settings:
    LOAD_U32 w0, COL_INK
    bl gui_fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #48
    mov x1, #48
    mov x2, #12
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl gui_fb_draw_rect
    mov x0, #76
    mov x1, #84
    adr x2, ui_set_title
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // BRIGHTNESS label + percent value.
    mov x0, #76
    mov x1, #300
    adr x2, ui_set_bright
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    adrp x9, g_settings_bright
    add x9, x9, :lo12:g_settings_bright
    ldr x9, [x9]
    adr x10, ui_bright_levels
    ldr w10, [x10, x9, lsl #2]         // level 0..1023
    mov w11, #100
    mul w10, w10, w11
    mov w11, #1023
    udiv w10, w10, w11                 // percent
    mov x0, #560
    mov x1, #290
    mov x2, x10
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #6
    bl gui_fb_draw_dec

    // VOLUME label + value.
    mov x0, #76
    mov x1, #700
    adr x2, ui_set_vol
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    adrp x9, g_settings_volume
    add x9, x9, :lo12:g_settings_volume
    ldr x9, [x9]
    mov x0, #560
    mov x1, #690
    mov x2, x9
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #6
    bl gui_fb_draw_dec

    // Brightness buttons.
    mov x0, #48
    mov x1, #1000
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #720
    mov x1, #1000
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #80
    mov x1, #1044
    adr x2, ui_set_bm
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    mov x0, #752
    mov x1, #1044
    adr x2, ui_set_bp
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    // Volume buttons.
    mov x0, #48
    mov x1, #1300
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #720
    mov x1, #1300
    mov x2, #672
    mov x3, #140
    LOAD_U32 w4, COL_CARD
    bl gui_fb_draw_rect
    mov x0, #80
    mov x1, #1344
    adr x2, ui_set_vm
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text
    mov x0, #752
    mov x1, #1344
    adr x2, ui_set_vp
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #4
    bl gui_fb_draw_text

    mov x0, #76
    mov x1, #1900
    adr x2, ui_set_hint
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    b ui_blit_backbuf

// ---- Public UI State & Touch/Hit-Test Controls (#56, #117) -------------
.global ui_set_screen
.type ui_set_screen, @function
ui_set_screen:
    adrp x9, g_ui_screen
    add x9, x9, :lo12:g_ui_screen
    str w0, [x9]
    b fb_ui_render

.global ui_set_drawer
.type ui_set_drawer, @function
ui_set_drawer:
    adrp x9, g_ui_drawer
    add x9, x9, :lo12:g_ui_drawer
    str w0, [x9]
    adrp x10, g_ui_screen
    add x10, x10, :lo12:g_ui_screen
    str wzr, [x10]
    b fb_ui_render

.global ui_set_focus
.type ui_set_focus, @function
ui_set_focus:
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    add w0, w0, #1
    str w0, [x9]
    b fb_ui_render

// ---- GUI HAL state wrappers (Phase 2) --------------------------------
.global gui_set_screen
.type gui_set_screen, @function
gui_set_screen:
    b ui_set_screen

.global gui_set_drawer
.type gui_set_drawer, @function
gui_set_drawer:
    b ui_set_drawer

.global gui_set_focus
.type gui_set_focus, @function
gui_set_focus:
    b ui_set_focus

.global gui_tap
.type gui_tap, @function
gui_tap:
    b ui_tap

// ui_tap(x0 = x, x1 = y) -> x0 = hit region id (0..7)
.global ui_tap
.type ui_tap, @function
ui_tap:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // x
    mov x20, x1                      // y

    adrp x9, g_ui_screen
    add x9, x9, :lo12:g_ui_screen
    ldr w10, [x9]
    cmp w10, #5
    b.eq tap_start
    cmp w10, #6
    b.eq tap_lumen
    cmp w10, #7
    b.eq tap_notes
    cmp w10, #8
    b.eq tap_calc
    cmp w10, #10
    b.eq tap_clock
    cmp w10, #11
    b.eq tap_settings
    cbz w10, tap_home

    // On Lock or Harness screen, tapping unlocks / returns Home
    str wzr, [x9]
    bl fb_ui_render
    mov x0, #0
    b tap_done

tap_home:
    // WP7 pivot header band (#125 tranche 3): y 92..252 selects the drawer
    // (0=CORE closes, 1/2/3 open CAPTURE/TOOLS/SYSTEM; same toggle semantics
    // as tile taps via tap_set_drawer, hit id 7 like other drawer taps).
    // X ranges mirror the pivot titles drawn in the screen-0 render.
    cmp x20, #92
    b.lo tap_home_grid
    cmp x20, #252
    b.hs tap_home_grid
    cmp x19, #250
    b.lo tap_piv_core
    cmp x19, #634
    b.lo tap_piv_cap
    cmp x19, #922
    b.lo tap_piv_tools
    cmp x19, #1210
    b.hs tap_miss
    mov w0, #3
    b tap_piv_go
tap_piv_core:
    mov w0, #0
    b tap_piv_go
tap_piv_cap:
    mov w0, #1
    b tap_piv_go
tap_piv_tools:
    mov w0, #2
tap_piv_go:
    bl tap_set_drawer
    bl fb_ui_render
    mov x0, #7
    b tap_done
tap_home_grid:
    // An open drawer overlays rows 2-3 cols 0-3 with two capability cards;
    // taps there query the drawer's capability instead of the tiles below.
    adrp x9, g_ui_drawer
    add x9, x9, :lo12:g_ui_drawer
    ldr w10, [x9]
    cbz w10, tap_grid
    cmp x20, #700
    b.lo tap_grid
    cmp x20, #1140
    b.hs tap_grid
    cmp x19, #10
    b.lo tap_grid
    cmp x19, #486
    b.hs tap_drawer_right

    // Left card is SYS.INFO in every drawer (#142 retired stub caps):
    // tap queries status -> daemon ACT:SYS.INFO (ALLOW_ALL policy).
    adr x0, ui_tap_p_status
    bl llm_host_query
    mov x0, #7
    b tap_done

tap_drawer_right:
    cmp x19, #954
    b.hs tap_grid
    adr x0, ui_tap_p_status
    bl llm_host_query
    mov x0, #8
    b tap_done

tap_grid:
    // Grid hit test: col = (x-10)/238, row = (y-252)/224 (#125 tranche 3:
    // origin moved below the pivot header band, pitch 240 -> 224).
    cmp x19, #10
    b.lo tap_miss
    cmp x19, #1430
    b.hs tap_miss
    cmp x20, #252
    b.lo tap_miss
    cmp x20, #2484
    b.hs tap_miss

    sub x9, x19, #10
    mov x10, #238
    udiv x9, x9, x10                 // col 0..5
    sub x10, x20, #252
    mov x11, #224
    udiv x10, x10, x11               // row 0..9

    cmp x10, #2
    b.hs tap_row2
    // Rows 0-1: Harness (cols 0-3) or Core (cols 4-5)
    cmp x9, #4
    b.hs tap_core
    mov w10, #1                      // focus box 0
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    str w10, [x9]
    adrp x9, g_ui_screen
    add x9, x9, :lo12:g_ui_screen
    mov w10, #2
    str w10, [x9]
    adr x0, ui_tap_p_status
    bl llm_host_query
    mov x0, #1
    b tap_done

tap_core:
    mov w10, #2                      // focus box 1
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    str w10, [x9]
    adr x0, ui_tap_p_status
    bl llm_host_query
    mov x0, #2
    b tap_done

tap_row2:
    cmp x10, #4
    b.hs tap_row4
    // Rows 2-3: Phone (0-1), Camera (2-3), Photos (4-5)
    cmp x9, #2
    b.hs tap_cam
    mov w10, #4                      // focus box 3
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    str w10, [x9]
    adr x0, ui_tap_p_phone
    bl llm_host_query
    mov x0, #2
    b tap_done

tap_cam:
    cmp x9, #4
    b.hs tap_photos
    mov w10, #3                      // focus box 2
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    str w10, [x9]
    mov w0, #1
    bl tap_set_drawer
    adr x0, ui_tap_p_cam
    bl llm_host_query
    mov x0, #7
    b tap_done

tap_photos:
    mov w0, #1
    bl tap_set_drawer
    bl fb_ui_render
    mov x0, #7
    b tap_done

tap_row4:
    cmp x10, #6
    b.hs tap_row6
    // Rows 4-5: IRQ (0-1) gets focus; Memory (2-3) and eMMC (4-5) are passive.
    cmp x9, #2
    b.hs 2f
    mov w10, #6                      // focus box 5 (IRQ)
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    str w10, [x9]
    adr x0, ui_tap_p_status
    bl llm_host_query
    mov x0, #2
    b tap_done
2:
    mov x0, #2
    b tap_done

tap_row6:
    cmp x10, #8
    b.hs tap_row8
    // Rows 6-7: Console tile (cols 0-3) opens the full-screen console;
    // the System tall tile (cols 4-5) is passive.
    cmp x9, #4
    b.hs 3f
    adrp x9, g_ui_screen
    add x9, x9, :lo12:g_ui_screen
    mov w10, #3
    str w10, [x9]
    bl fb_ui_render
    mov x0, #2
    b tap_done
3:
    mov x0, #2
    b tap_done

tap_row8:
    // Rows 8-9: Shell (0-1), Settings (2-3), System tall (4-5)
    cmp x9, #2
    b.hs 4f
    mov w0, #2
    bl tap_set_drawer
    bl fb_ui_render
    mov x0, #7
    b tap_done
4:
    cmp x9, #4
    b.hs 5f
    mov w0, #3
    bl tap_set_drawer
    bl fb_ui_render
    mov x0, #7
    b tap_done
5:
    mov x0, #2
    b tap_done

tap_miss:
    mov x0, #-1
tap_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// screen 11 trampoline: call screen_11_tap, then restore ui_tap's frame.
tap_screen_11:
    bl screen_11_tap
    b tap_done

// screen 11 (Settings) tap handler — BRIGHT-/+, VOL-/+ buttons.
// Bands: bright y[1000,1140), vol y[1300,1440); x<720 = minus.
// Hits 60/61/62/63, clamped brightness idx 0..8 and volume 0..15.
// Calls pwm_set_level + notes_save and re-renders the numbers.
.type screen_11_tap, @function
screen_11_tap:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov x19, x0                      // save x
    mov x20, x1                      // save y

    cmp x20, #1000
    b.lo .s11_miss
    cmp x20, #1140
    b.lo .s11_bright
    cmp x20, #1300
    b.lo .s11_miss
    cmp x20, #1440
    b.lo .s11_vol
    b .s11_miss

.s11_bright:
    adrp x11, g_settings_bright
    add x11, x11, :lo12:g_settings_bright
    ldr x9, [x11]
    cmp x19, #720
    b.lo .s11_b_minus
    add x9, x9, #1
    mov x10, #8
    cmp x9, x10
    csel x9, x9, x10, le
    mov w21, #61
    b .s11_b_apply
.s11_b_minus:
    sub x9, x9, #1
    cmp x9, #0
    csel x9, xzr, x9, lt
    mov w21, #60
.s11_b_apply:
    str x9, [x11]
    adr x10, ui_bright_levels
    ldr w0, [x10, x9, lsl #2]        // level for new idx
    bl pwm_set_level
    bl notes_save
    b .s11_done

.s11_vol:
    adrp x11, g_settings_volume
    add x11, x11, :lo12:g_settings_volume
    ldr x9, [x11]
    cmp x19, #720
    b.lo .s11_v_minus
    add x9, x9, #1
    mov x10, #15
    cmp x9, x10
    csel x9, x9, x10, le
    mov w21, #63
    b .s11_v_apply
.s11_v_minus:
    sub x9, x9, #1
    cmp x9, #0
    csel x9, xzr, x9, lt
    mov w21, #62
.s11_v_apply:
    str x9, [x11]
    bl notes_save

.s11_done:
    bl fb_ui_render
    mov x0, x21
    b .s11_ret
.s11_miss:
    mov x0, #-1
.s11_ret:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// tap_set_drawer(w0 = drawer id) — toggle that drawer open/closed.
tap_set_drawer:
    adrp x9, g_ui_drawer
    add x9, x9, :lo12:g_ui_drawer
    ldr w10, [x9]
    cmp w10, w0
    csel w10, wzr, w0, eq
    str w10, [x9]
    ret

// Screen 6 tap trampoline: coords are in x19/x20 (ui_tap frame).
tap_lumen:
    mov x0, x19
    mov x1, x20
    bl home_tap
    b tap_done

// Screen 7 (Notes) tap: y bands [200,360)...[680,840) select slot 0..3.
// Hit id = 20 + slot.
tap_notes:
    cmp x20, #200
    b.lo tap_miss
    cmp x20, #840
    b.hs tap_miss
    cmp x19, #48
    b.lo tap_miss
    cmp x19, #1392
    b.hs tap_miss
    sub x9, x20, #200
    mov x10, #160
    udiv w21, w9, w10              // slot (preserved across render)
    adrp x10, g_note_focus
    add x10, x10, :lo12:g_note_focus
    str w21, [x10]
    bl fb_ui_render
    add x0, x21, #20
    b tap_done

// Screen 8 (Calculator) tap: key grid origin (48,480), pitch (340,180),
// tile 312x160. Key codes: 0..9 digits, 10=/ 11=* 12=- 13=+ 14== 15=C.
// Hit id returned = key code.
tap_calc:
    cmp x19, #48
    b.lo tap_miss
    cmp x20, #480
    b.lo tap_miss
    sub x9, x19, #48
    mov x10, #340
    udiv x21, x9, x10              // col
    msub x9, x21, x10, x9
    cmp x9, #312
    b.hs tap_miss
    cmp x21, #4
    b.hs tap_miss
    sub x9, x20, #480
    mov x10, #180
    udiv x22, x9, x10              // row
    msub x9, x22, x10, x9
    cmp x9, #160
    b.hs tap_miss
    cmp x22, #4
    b.hs tap_miss
    mov x9, x22
    lsl x9, x9, #2
    add x9, x9, x21                // idx 0..15
    adr x10, calc_keymap
    ldrb w21, [x10, x9]            // w21 = key code (hit id)
    cmp w21, #14
    b.eq calc_key_eq
    cmp w21, #15
    b.eq calc_key_clear
    cmp w21, #10
    b.lo calc_key_digit
    // operator key: op = 14 - code  (+=1 -=2 *=3 /=4)
    mov w9, #14
    sub w9, w9, w21
    adrp x10, g_calc_fresh
    add x10, x10, :lo12:g_calc_fresh
    ldr w11, [x10]
    cbnz w11, calc_op_store
    adrp x11, g_calc_op
    add x11, x11, :lo12:g_calc_op
    ldr w12, [x11]
    cbz w12, calc_op_acc_eq_entry
    bl calc_apply
    adrp x11, g_calc_acc
    add x11, x11, :lo12:g_calc_acc
    str w0, [x11]
    b calc_op_store
calc_op_acc_eq_entry:
    adrp x11, g_calc_entry
    add x11, x11, :lo12:g_calc_entry
    ldr w12, [x11]
    adrp x11, g_calc_acc
    add x11, x11, :lo12:g_calc_acc
    str w12, [x11]
calc_op_store:
    adrp x11, g_calc_op
    add x11, x11, :lo12:g_calc_op
    str w9, [x11]
    adrp x11, g_calc_fresh
    add x11, x11, :lo12:g_calc_fresh
    mov w12, #1
    str w12, [x11]
    b calc_key_done
calc_key_digit:
    adrp x10, g_calc_fresh
    add x10, x10, :lo12:g_calc_fresh
    ldr w11, [x10]
    cbz w11, calc_digit_append
    adrp x11, g_calc_entry
    add x11, x11, :lo12:g_calc_entry
    str wzr, [x11]
    adrp x10, g_calc_fresh
    add x10, x10, :lo12:g_calc_fresh
    str wzr, [x10]
calc_digit_append:
    adrp x11, g_calc_entry
    add x11, x11, :lo12:g_calc_entry
    ldr w12, [x11]
    movz w13, #0xE0FF
    movk w13, #0x05F5, lsl #16       // 99999999
    cmp w12, w13
    b.hi calc_key_done             // cap: ignore further digits
    mov x13, #10
    mul w12, w12, w13
    add w12, w12, w21
    str w12, [x11]
    b calc_key_done
calc_key_eq:
    adrp x11, g_calc_op
    add x11, x11, :lo12:g_calc_op
    ldr w12, [x11]
    cbz w12, calc_key_done
    bl calc_apply
    adrp x11, g_calc_acc
    add x11, x11, :lo12:g_calc_acc
    str w0, [x11]
    adrp x11, g_calc_entry
    add x11, x11, :lo12:g_calc_entry
    str w0, [x11]
    adrp x11, g_calc_op
    add x11, x11, :lo12:g_calc_op
    str wzr, [x11]
    adrp x11, g_calc_fresh
    add x11, x11, :lo12:g_calc_fresh
    mov w12, #1
    str w12, [x11]
    b calc_key_done
calc_key_clear:
    adrp x11, g_calc_entry
    add x11, x11, :lo12:g_calc_entry
    str wzr, [x11]
    adrp x11, g_calc_acc
    add x11, x11, :lo12:g_calc_acc
    str wzr, [x11]
    adrp x11, g_calc_op
    add x11, x11, :lo12:g_calc_op
    str wzr, [x11]
    adrp x11, g_calc_fresh
    add x11, x11, :lo12:g_calc_fresh
    mov w12, #1
    str w12, [x11]
calc_key_done:
    bl fb_ui_render
    mov x0, x21
    b tap_done

// calc_apply() -> w0 = acc `op` entry (op 0: acc unchanged; /0 -> 0).
calc_apply:
    adrp x9, g_calc_acc
    add x9, x9, :lo12:g_calc_acc
    ldr w0, [x9]
    adrp x9, g_calc_op
    add x9, x9, :lo12:g_calc_op
    ldr w1, [x9]
    adrp x9, g_calc_entry
    add x9, x9, :lo12:g_calc_entry
    ldr w2, [x9]
    cmp w1, #1
    b.eq ca_add
    cmp w1, #2
    b.eq ca_sub
    cmp w1, #3
    b.eq ca_mul
    cmp w1, #4
    b.eq ca_div
    ret
ca_add:
    add w0, w0, w2
    ret
ca_sub:
    sub w0, w0, w2
    ret
ca_mul:
    mul w0, w0, w2
    ret
ca_div:
    cbz w2, ca_div0
    sdiv w0, w0, w2
    ret
ca_div0:
    mov w0, #0
    ret

// key codes by grid idx (row-major): 15=C 10=/ 11=* 12=- / 7 8 9 13=+ /
// 4 5 6 14== / 1 2 3 0
calc_keymap:
    .byte 15, 10, 11, 12, 7, 8, 9, 13, 4, 5, 6, 14, 1, 2, 3, 0

// ---- Screen 5 (START/HOME) hit-test (#138) ------------------------------
// Same grid formula as tap_grid. Tile index 0..13 (0=AINA, 1=All apps,
// 2=Phone, 3=Messages, 4=People, 5=Camera, 6=Photos, 7=Music, 8=Browser,
// 9=Mail, 10=Calendar, 11=Maps, 12=Weather, 13=Settings); hit id = idx+11
// (11..24), status strip = 10, miss = -1. Existing ids 0..8 untouched.
// x19=hit id is stashed in callee-saved x19 across llm_host_query calls.
tap_start:
    cmp x20, #84
    b.hs ts_tiles
    mov x0, #10                      // status strip tap (long-press is separate)
    b tap_done
ts_tiles:
    cmp x19, #10
    b.lo tap_miss
    cmp x19, #1430
    b.hs tap_miss
    cmp x20, #100
    b.lo tap_miss
    cmp x20, #2492
    b.hs tap_miss
    sub x9, x19, #10
    mov x10, #238
    udiv x9, x9, x10                 // col 0..5
    sub x10, x20, #100
    mov x11, #240
    udiv x10, x10, x11               // row 0..9
    lsr w11, w10, #1                 // tile row 0..4
    lsr w12, w9, #1                  // col pair 0..2
    cbz w11, ts_row0
    sub w13, w11, #1
    mov w14, #3
    mul w13, w13, w14
    add w13, w13, w12
    add w13, w13, #2                 // idx = 2 + (trow-1)*3 + cpairs
    b ts_have_idx
ts_row0:
    cmp w12, #2
    b.hs ts_allapps
    mov w13, #0                      // AINA spans col pairs 0-1
    b ts_have_idx
ts_allapps:
    mov w13, #1
ts_have_idx:
    add w14, w13, #11                // hit id 11..24
    mov x19, x14
    adrp x9, g_home_focus
    add x9, x9, :lo12:g_home_focus
    str w13, [x9]
    adrp x9, g_home_focus_set
    add x9, x9, :lo12:g_home_focus_set
    mov w9, #1
    str w9, [x9]
    bl fb_ui_render                  // show focus on the tapped tile
    adrp x9, g_home_focus            // w13 is caller-saved: reload the index
    add x9, x9, :lo12:g_home_focus
    ldr w13, [x9]
    cmp w13, #0
    b.eq ts_by_llm_status
    cmp w13, #2
    b.eq ts_by_llm_phone
    cmp w13, #5
    b.eq ts_by_llm_cam
    cmp w13, #13
    b.eq ts_by_llm_status
    mov x0, x19                      // stub tiles: focus + hit id only
    b tap_done
ts_by_llm_status:
    adr x0, ui_tap_p_status
    bl llm_host_query
    mov x0, x19
    b tap_done
ts_by_llm_phone:
    adr x0, ui_tap_p_phone
    bl llm_host_query
    mov x0, x19
    b tap_done
ts_by_llm_cam:
    adr x0, ui_tap_p_cam
    bl llm_host_query
    mov x0, x19
    b tap_done

// ui_status_long_press(x0 = x, x1 = y) -> x0 = resulting screen id
// HOME<->Diagnostics gesture (#138): long-press on the status strip.
// Screen 5 -> 0 anywhere on the strip (y<84); screen 0 -> 5 only from
// the strip (y<84); elsewhere returns -1 and changes nothing. The keypad
// LONG path on screen 5 calls ui_set_screen(0) directly (it has no y).
.global ui_status_long_press
.type ui_status_long_press, @function
ui_status_long_press:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    adrp x9, g_ui_screen
    add x9, x9, :lo12:g_ui_screen
    ldr w10, [x9]
    cmp w10, #5
    b.eq slp_to_diag
    cbnz w10, slp_none
    cmp x20, #84                     // screen 0: strip only
    b.hs slp_none
    mov w0, #5
    bl ui_set_screen
    mov x0, #5
    b slp_done
slp_to_diag:
    cmp x20, #84
    b.hs slp_none
    mov w0, #0
    bl ui_set_screen
    mov x0, #0
    b slp_done
slp_none:
    mov x0, #-1
slp_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.section .rodata
.balign 4
// Brightness level table for the Settings screen (idx 0..8 → PWM level).
ui_bright_levels:
    .word 0, 128, 256, 384, 512, 640, 768, 896, 1023
ui_set_title:   .asciz "SETTINGS"
ui_set_bright:  .asciz "BRIGHTNESS"
ui_set_vol:     .asciz "VOLUME"
ui_set_bm:      .asciz "BRIGHT -"
ui_set_bp:      .asciz "BRIGHT +"
ui_set_vm:      .asciz "VOL -"
ui_set_vp:      .asciz "VOL +"
ui_set_hint:    .asciz "VOLUME APPLIES WITH AUDIO DRIVER"
ui_top_left:   .asciz "ainaos v0.1"
ui_sim1:       .asciz "SIM1"
ui_sim2:       .asciz "SIM2"
ui_harness_1:  .asciz "AINA HARNESS: READY (LLM STAGE NEXT)"
ui_harness_2:  .asciz "WDT:OFF  MMU:ON  GIC:32B  FB:RGBA8888"
ui_llm_live:   .asciz "AINA: READY"
ui_llm_toks:   .asciz "TOK/S"
ui_t1_hdr:     .asciz "CORE / BOOT"
ui_t2_hdr:     .asciz "IRQ / TIMER"
ui_t3_hdr:     .asciz "MEMORY / MMU"
ui_t4_hdr:     .asciz "eMMC / MSDC0"
ui_lbl_dtb:    .asciz "DTB : "
ui_lbl_fb:     .asciz "FB  : "
ui_lbl_w:      .asciz "W   : "
ui_lbl_h:      .asciz "H   : "
ui_lbl_mpid:   .asciz "MPID: "
ui_lbl_ovl:    .asciz "OVL : "
ui_lbl_src:    .asciz "SRC : "
ui_lbl_freq:   .asciz "FREQ: "
ui_lbl_up:     .asciz "UP  : "
ui_lbl_irqs:   .asciz "IRQS: "
ui_lbl_tick:   .asciz "TICK: "
ui_lbl_task:   .asciz "TASK: "
ui_lbl_uptime: .asciz "UPTIME (s)"
ui_mem_3g:     .asciz "3.0 GB"
ui_sys_mem:    .asciz "MEM: 3.0 GB  MMU: 1GB BLOCKS"
ui_sys_fb:     .asciz "FB : 1440x2560 RGBA8888"
ui_emmc_qemu:  .asciz "QEMU"
ui_mmc_init:   .asciz "MSDC0 INIT"
ui_mem_1:      .asciz "MMU : 1GB BLOCKS (TTBR0)"
ui_mem_2:      .asciz "RAM : 40000000..EBFFFFFF"
ui_mem_3:      .asciz "HIGH: F0200000..F1FBFFFF"
ui_mem_4:      .asciz "VRAM: EC000000..FFFFFFFF"
ui_lbl_dtbf:   .asciz "DTBF: "
ui_lbl_init:   .asciz "INIT: "
ui_lbl_rca:    .asciz "RCA : "
ui_lbl_blks:   .asciz "BLK : "
ui_lbl_caps:   .asciz "CAPS: "
ui_lbl_cfg:    .asciz "CFG : "
ui_lbl_sts:    .asciz "STS : "
ui_mmc_qemu:   .asciz "HOST: QEMU VIRT (NO MSDC0)"
ui_con_hdr:    .asciz "CONSOLE / BOOT LOG"
ui_tile_harness: .asciz "Harness"
ui_tile_core:  .asciz "Core"
ui_tile_phone: .asciz "Phone"
ui_tile_camera: .asciz "Camera"
ui_tile_photos: .asciz "Photos"
ui_tile_irq:   .asciz "IRQ"
ui_tile_memory: .asciz "Memory"
ui_tile_emmc:  .asciz "eMMC"
ui_tile_shell: .asciz "Shell"
ui_tile_settings: .asciz "Settings"
ui_tile_system: .asciz "System"
ui_drw_cap:    .asciz "DRAWER: CAPTURE"
ui_drw_tools:  .asciz "DRAWER: TOOLS"
ui_drw_sys:    .asciz "DRAWER: SYSTEM"
ui_piv_core:   .asciz "CORE"
ui_piv_cap:    .asciz "CAPTURE"
ui_piv_tools:  .asciz "TOOLS"
ui_piv_sys:    .asciz "SYSTEM"
ui_lbl_calls:  .asciz "CALLS: "
ui_cap_last_hdr: .asciz "LAST CAPABILITY RESULT:"
ui_lock_hr:    .asciz "12"
ui_lock_min:   .asciz "09"
ui_lock_date:  .asciz "DEC 09  TUE"
ui_lock_n1:    .asciz "KERNEL: MMU+GIC+NEON ONLINE"
ui_lock_n2:    .asciz "DAEMON: EL0 LLM + 6 CAPABILITIES"
ui_lock_open:  .asciz "PUSH THIS SLAB UP TO OPEN"
ui_hws_title:  .asciz "AINA HARNESS WORKSPACE"
ui_notes_title: .asciz "NOTES"
ui_notes_empty: .asciz "(empty)"
ui_clock_title: .asciz "CLOCK"
ui_clk_tzm:   .asciz "TZ -"
ui_clk_tzp:   .asciz "TZ +"
ui_clk_almm:  .asciz "ALARM -"
ui_clk_almp:  .asciz "ALARM +"
ui_clock_arm:   .asciz "ARM ALARM"
ui_clock_disarm: .asciz "DISARM ALARM"
ui_clock_alarm_lbl: .asciz "ALARM"
ui_clock_armed: .asciz "ARMED"
ui_clock_off:   .asciz "OFF"
ui_clock_hint:  .asciz "SET TIME: SHELL CLOCK SET"
ui_set_title:   .asciz "SETTINGS"
ui_set_bright:  .asciz "BRIGHTNESS"
ui_set_vol:     .asciz "VOLUME"
ui_set_bm:      .asciz "BRIGHT -"
ui_set_bp:      .asciz "BRIGHT +"
ui_set_vm:      .asciz "VOL -"
ui_set_vp:      .asciz "VOL +"
ui_set_hint:    .asciz "VOLUME APPLIES WITH AUDIO DRIVER"
ui_bright_levels:
    .word 0, 128, 256, 384, 512, 640, 768, 896, 1023
ui_calc_title:  .asciz "CALCULATOR"
ui_files_title: .asciz "FILES"
ui_files_none:  .asciz "GPT: NO VALID PARTITION TABLE"
ui_calc_c:     .asciz "C"
ui_calc_div:   .asciz "/"
ui_calc_mul:   .asciz "*"
ui_calc_minus: .asciz "-"
ui_calc_plus:  .asciz "+"
ui_calc_eq:    .asciz "="
ui_d0: .asciz "0"
ui_d1: .asciz "1"
ui_d2: .asciz "2"
ui_d3: .asciz "3"
ui_d4: .asciz "4"
ui_d5: .asciz "5"
ui_d6: .asciz "6"
ui_d7: .asciz "7"
ui_d8: .asciz "8"
ui_d9: .asciz "9"
    .align 3
calc_labels:
    .quad ui_calc_c, ui_calc_div, ui_calc_mul, ui_calc_minus
    .quad ui_d7, ui_d8, ui_d9, ui_calc_plus
    .quad ui_d4, ui_d5, ui_d6, ui_calc_eq
    .quad ui_d1, ui_d2, ui_d3, ui_d0
ui_hws_prm:    .asciz "PROMPT:"
ui_hws_k1:     .asciz "STATUS"
ui_hws_k2:     .asciz "CAM"
ui_hws_k3:     .asciz "WIFI"
ui_hws_k4:     .asciz "PHONE"
ui_tap_p_status: .asciz "status"
ui_tap_p_cam:    .asciz "cam"
ui_tap_p_wifi:   .asciz "wifi"
ui_tap_p_phone:  .asciz "phone"

.balign 4
ui_focus_boxes:
    .word 10,  252,  944, 440        // 1: Harness (4x2)
    .word 962, 252,  468, 440        // 2: Core (2x2)
    .word 486, 700,  468, 440        // 3: Camera (2x2)
    .word 10,  700,  468, 440        // 4: Phone (2x2)
    .word 962, 700,  468, 440        // 5: Photos (2x2)
    .word 10,  1148, 468, 440        // 6: IRQ (2x2)
    .word 486, 1148, 468, 440        // 7: Memory (2x2)
    .word 962, 1148, 468, 440        // 8: eMMC (2x2)
    .word 10,  1596, 944, 440        // 9: Console (4x2)
    .word 10,  2044, 468, 440        // 10: Shell (2x2)
    .word 486, 2044, 468, 440        // 11: Settings (2x2)
    .word 962, 1596, 468, 888        // 12: System (2x4)
ui_fcon_hdr:   .asciz "AINAOS FULL CONSOLE"
ui_fcon_foot:  .asciz "ESC/HOME: DASHBOARD   ANSI SGR + CURSOR LIVE"
ui_demo_title: .asciz "TOOLKIT DEMO"
ui_demo_btn1:  .asciz "ACCENT BUTTON"
ui_demo_btn2:  .asciz "DARK BUTTON"
ui_demo_tile:  .asciz "DEMO TILE"
ui_demo_focus: .asciz "FOCUS"
ui_demo_base:  .asciz "FB BASE"
ui_demo_foot:  .asciz "gui_fb_* PRIMITIVES ONLY"
ui_home_wordmark: .asciz "ainaos"
ui_home_aina_t:   .asciz "AINA"
ui_home_ask:      .asciz "Ask me anything"
ui_home_allapps:  .asciz "All apps"
ui_home_phone:    .asciz "Phone"
ui_home_messages: .asciz "Messages"
ui_home_people:   .asciz "People"
ui_home_camera:   .asciz "Camera"
ui_home_photos:   .asciz "Photos"
ui_home_music:    .asciz "Music"
ui_home_browser:  .asciz "Browser"
ui_home_mail:     .asciz "Mail"
ui_home_calendar: .asciz "Calendar"
ui_home_maps:     .asciz "Maps"
ui_home_weather:  .asciz "Weather"
ui_home_settings: .asciz "Settings"

.balign 4
.global ui_home_boxes
ui_home_boxes:
    .word 10,   100,  944, 472        // 0: AINA (4x2)
    .word 962,  100,  468, 472        // 1: All apps
    .word 10,   580,  468, 472        // 2: Phone
    .word 486,  580,  468, 472        // 3: Messages
    .word 962,  580,  468, 472        // 4: People
    .word 10,   1060, 468, 472        // 5: Camera
    .word 486,  1060, 468, 472        // 6: Photos
    .word 962,  1060, 468, 472        // 7: Music
    .word 10,   1540, 468, 472        // 8: Browser
    .word 486,  1540, 468, 472        // 9: Mail
    .word 962,  1540, 468, 472        // 10: Calendar
    .word 10,   2020, 468, 472        // 11: Maps
    .word 486,  2020, 468, 472        // 12: Weather
    .word 962,  2020, 468, 472        // 13: Settings
