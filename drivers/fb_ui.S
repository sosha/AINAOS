// drivers/fb_ui.S — Diagnostic console capture & Slab-Metro tile dashboard (#38 / docs/gui-spec.md).
//
// Captures every character passed to uart_putc into a 28x52 ring buffer (works
// without a serial cable) and renders the Slab-Metro diagnostic screen to g_fb_base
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
    .zero 4                          // 0=HOME, 1=LOCK, 2=HARNESS
.global g_ui_drawer
g_ui_drawer:
    .zero 4                          // 0=CORE, 1=CAPTURE, 2=TOOLS, 3=SYSTEM
.global g_ui_focus_p1
g_ui_focus_p1:
    .zero 4                          // 0=none, 1..6 = focus index + 1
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
    bl fb_draw_text

    add x0, x19, #96                 // 6 chars * 16 px
    mov x1, x20
    mov x2, x21
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    mov w6, w22
    bl fb_draw_hex

    ldp x21, x22, [sp], #16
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
    bl fb_draw_text

    ldp x2, xzr, [sp], #16
    add x0, x19, #96
    mov x1, x20
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_dec

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_draw_icon(x0=x, x1=y, x2=icon_id, w3=col) — 2px monochrome geometric icons
// Preserves x19-x30.
fb_draw_icon:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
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
    b icon_chip

icon_core:
    // Concentric 2px rings (CPU/AINA core)
    mov x0, x19
    mov x1, x20
    mov x2, #28
    mov x3, #28
    mov w4, #2
    mov w5, w21
    bl fb_rect_outline
    add x0, x19, #8
    add x1, x20, #8
    mov x2, #12
    mov x3, #12
    mov w4, w21
    bl fb_rect
    b icon_done

icon_irq:
    // Step pulse waveform (2px stroke)
    mov x0, x19
    add x1, x20, #16
    mov x2, #8
    mov x3, #2
    mov w4, w21
    bl fb_rect
    add x0, x19, #8
    add x1, x20, #4
    mov x2, #2
    mov x3, #14
    mov w4, w21
    bl fb_rect
    add x0, x19, #8
    add x1, x20, #4
    mov x2, #10
    mov x3, #2
    mov w4, w21
    bl fb_rect
    add x0, x19, #18
    add x1, x20, #4
    mov x2, #2
    mov x3, #20
    mov w4, w21
    bl fb_rect
    add x0, x19, #18
    add x1, x20, #22
    mov x2, #10
    mov x3, #2
    mov w4, w21
    bl fb_rect
    b icon_done

icon_mmu:
    // 2x2 page-table grid (2px outline + cross)
    mov x0, x19
    mov x1, x20
    mov x2, #28
    mov x3, #28
    mov w4, #2
    mov w5, w21
    bl fb_rect_outline
    add x0, x19, #13
    mov x1, x20
    mov x2, #2
    mov x3, #28
    mov w4, w21
    bl fb_rect
    mov x0, x19
    add x1, x20, #13
    mov x2, #28
    mov x3, #2
    mov w4, w21
    bl fb_rect
    b icon_done

icon_chip:
    // eMMC/storage block with top notch
    add x0, x19, #4
    mov x1, x20
    mov x2, #20
    mov x3, #28
    mov w4, #2
    mov w5, w21
    bl fb_rect_outline
    add x0, x19, #9
    add x1, x20, #6
    mov x2, #10
    mov x3, #6
    mov w4, w21
    bl fb_rect
    add x0, x19, #9
    add x1, x20, #16
    mov x2, #10
    mov x3, #2
    mov w4, w21
    bl fb_rect

icon_done:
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

    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x25, [x9]                    // x25 = real frontbuffer g_fb_base
    cbz x25, ui_ret_early

    // Render offscreen in 0x59000000 for tear-free composition (#56)
    movz x26, #0x5900, lsl #16
    str x26, [x9]

    adrp x10, g_ui_screen
    add x10, x10, :lo12:g_ui_screen
    ldr w10, [x10]
    cmp w10, #1
    b.eq ui_screen_lock
    cmp w10, #2
    b.eq ui_screen_harness
    cmp w10, #3
    b.eq ui_screen_console

    // Screen 0: HOME (Metro Panorama + Accordion Drawers)
    LOAD_U32 w0, COL_INK
    bl fb_clear

    // Top Status Strip (y=0..84)
    mov x0, #0
    mov x1, #82
    mov x2, #1440
    mov x3, #3
    LOAD_U32 w4, COL_MUTED
    bl fb_rect

    mov x0, #48
    mov x1, #28
    adr x2, ui_top_left
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #1008
    mov x1, #28
    adr x2, ui_top_right
    LOAD_U32 w3, COL_LIME
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    // 3. Panorama Hero — baked Gucina wordmark (matches the LK splash):
    // "aina" in COL_MUTED + "os" in COL_PAPER, 380x87 bitmap at (48,96).
    mov x0, #48
    mov x1, #96
    LOAD_U32 w2, COL_MUTED
    LOAD_U32 w3, COL_PAPER
    bl fb_draw_wordmark

    mov x0, #48
    mov x1, #200
    adr x2, ui_hero_sub
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    // 4. Pinned AINA Harness Bar (y=248..360)
    mov x0, #48
    mov x1, #248
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_PAPER
    bl fb_rect

    mov x0, #48
    mov x1, #248
    mov x2, #22
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl fb_rect

    // Check if resident LLM SHM at 0x58000000 has live telemetry (magic="AINA" && req_cnt>0)
    movz x24, #0x5800, lsl #16
    ldr w9, [x24, #0x00]
    movz w10, #0x4E41
    movk w10, #0x4149, lsl #16
    cmp w9, w10
    b.ne ui_harness_static
    ldr w9, [x24, #0x1C]
    cbz w9, ui_harness_static

    mov x0, #88
    mov x1, #268
    adr x2, ui_llm_live
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #400
    mov x1, #268
    add x2, x24, #0xC0               // shm_action
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #760
    mov x1, #268
    ldr w2, [x24, #0x08]             // shm_tokens_per_s
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_dec

    mov x0, #920
    mov x1, #268
    adr x2, ui_llm_toks
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #88
    mov x1, #314
    add x2, x24, #0x60               // shm_reply
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text
    b ui_harness_done

ui_harness_static:
    mov x0, #88
    mov x1, #268
    adr x2, ui_harness_1
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #88
    mov x1, #314
    adr x2, ui_harness_2
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text
ui_harness_done:
    adrp x9, g_ui_drawer
    add x9, x9, :lo12:g_ui_drawer
    ldr w9, [x9]
    cbnz w9, ui_drawer_caps

    // 5. Metro Tiles Row 1 (y=384, h=324)
    // Left tile: CORE / BOOT (orange)
    mov x0, #48
    mov x1, #384
    mov x2, #656
    mov x3, #324
    LOAD_U32 w4, COL_ORANGE
    bl fb_rect

    mov x0, #72
    mov x1, #404
    adr x2, ui_t1_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #648
    mov x1, #404
    mov x2, #0
    LOAD_U32 w3, COL_INK
    bl fb_draw_icon

    adrp x9, g_dtb_addr
    add x9, x9, :lo12:g_dtb_addr
    ldr x3, [x9]
    mov x0, #72
    mov x1, #460
    adr x2, ui_lbl_dtb
    mov w4, #16
    bl ui_kv_hex

    mov x3, x25
    mov x0, #72
    mov x1, #500
    adr x2, ui_lbl_fb
    mov w4, #8
    bl ui_kv_hex

    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w3, [x9]
    mov x0, #72
    mov x1, #540
    adr x2, ui_lbl_w
    bl ui_kv_dec

    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w3, [x9]
    mov x0, #360
    mov x1, #540
    adr x2, ui_lbl_h
    bl ui_kv_dec

    mrs x3, mpidr_el1
    mov x0, #72
    mov x1, #580
    adr x2, ui_lbl_mpid
    mov w4, #8
    bl ui_kv_hex

    adrp x9, g_fb_ovl_en
    add x9, x9, :lo12:g_fb_ovl_en
    ldr w3, [x9]
    mov x0, #72
    mov x1, #620
    adr x2, ui_lbl_ovl
    mov w4, #4
    bl ui_kv_hex

    adrp x9, g_fb_source
    add x9, x9, :lo12:g_fb_source
    ldr w3, [x9]
    mov x0, #360
    mov x1, #620
    adr x2, ui_lbl_src
    bl ui_kv_dec

    // Right tile: IRQ / TIMER (sky)
    mov x0, #736
    mov x1, #384
    mov x2, #656
    mov x3, #324
    LOAD_U32 w4, COL_SKY
    bl fb_rect

    mov x0, #760
    mov x1, #404
    adr x2, ui_t2_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #1336
    mov x1, #404
    mov x2, #1
    LOAD_U32 w3, COL_INK
    bl fb_draw_icon

    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x3, [x9]
    mov x0, #760
    mov x1, #460
    adr x2, ui_lbl_freq
    bl ui_kv_dec

    bl timer_uptime_ms
    mov x3, x0
    mov x0, #760
    mov x1, #500
    adr x2, ui_lbl_up
    bl ui_kv_dec

    adrp x9, g_irq_counter
    add x9, x9, :lo12:g_irq_counter
    ldr x3, [x9]
    mov x0, #760
    mov x1, #540
    adr x2, ui_lbl_irqs
    bl ui_kv_dec

    adrp x9, g_tick_counter
    add x9, x9, :lo12:g_tick_counter
    ldr x3, [x9]
    mov x0, #760
    mov x1, #580
    adr x2, ui_lbl_tick
    bl ui_kv_dec

    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr w3, [x9]
    mov x0, #760
    mov x1, #620
    adr x2, ui_lbl_task
    bl ui_kv_dec

    // 6. Metro Tiles Row 2 (y=732, h=324)
    // Left tile: MEMORY / MMU (lilac)
    mov x0, #48
    mov x1, #732
    mov x2, #656
    mov x3, #324
    LOAD_U32 w4, COL_LILAC
    bl fb_rect

    mov x0, #72
    mov x1, #752
    adr x2, ui_t3_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #648
    mov x1, #752
    mov x2, #2
    LOAD_U32 w3, COL_INK
    bl fb_draw_icon

    mov x0, #72
    mov x1, #808
    adr x2, ui_mem_1
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text

    mov x0, #72
    mov x1, #848
    adr x2, ui_mem_2
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text

    mov x0, #72
    mov x1, #888
    adr x2, ui_mem_3
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text

    mov x0, #72
    mov x1, #928
    adr x2, ui_mem_4
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text

    adrp x9, g_fb_dtb_fb
    add x9, x9, :lo12:g_fb_dtb_fb
    ldr x3, [x9]
    mov x0, #72
    mov x1, #968
    adr x2, ui_lbl_dtbf
    mov w4, #8
    bl ui_kv_hex

    // Right tile: eMMC / MSDC0 (lime)
    mov x0, #736
    mov x1, #732
    mov x2, #656
    mov x3, #324
    LOAD_U32 w4, COL_LIME
    bl fb_rect

    mov x0, #760
    mov x1, #752
    adr x2, ui_t4_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #1336
    mov x1, #752
    mov x2, #3
    LOAD_U32 w3, COL_INK
    bl fb_draw_icon

#ifdef PLATFORM_MT6795
    adrp x9, g_mmc_initialized
    add x9, x9, :lo12:g_mmc_initialized
    ldr x3, [x9]
    mov x0, #760
    mov x1, #808
    adr x2, ui_lbl_init
    bl ui_kv_dec

    adrp x9, g_mmc_rca
    add x9, x9, :lo12:g_mmc_rca
    ldr w3, [x9]
    mov x0, #1060
    mov x1, #808
    adr x2, ui_lbl_rca
    mov w4, #4
    bl ui_kv_hex

    adrp x9, g_mmc_block_size
    add x9, x9, :lo12:g_mmc_block_size
    ldr w3, [x9]
    mov x0, #760
    mov x1, #848
    adr x2, ui_lbl_blks
    bl ui_kv_dec

    adrp x9, g_mmc_capacity_blocks
    add x9, x9, :lo12:g_mmc_capacity_blocks
    ldr x3, [x9]
    mov x0, #760
    mov x1, #888
    adr x2, ui_lbl_caps
    bl ui_kv_dec

    movz x1, #0x1123, lsl #16        // MSDC0_CFG (0x11230000) via guarded peek32
    bl peek32
    mov x3, x0
    mov x0, #760
    mov x1, #928
    adr x2, ui_lbl_cfg
    mov w4, #8
    bl ui_kv_hex

    movz x1, #0x1123, lsl #16
    movk x1, #0x003C                 // SDC_STS (0x1123003C) via guarded peek32
    bl peek32
    mov x3, x0
    mov x0, #760
    mov x1, #968
    adr x2, ui_lbl_sts
    mov w4, #8
    bl ui_kv_hex
#else
    mov x0, #760
    mov x1, #808
    adr x2, ui_mmc_qemu
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text
#endif

    // 7. Diagnostic Console Slab (x=48, y=1080, w=1344, h=1168)
ui_home_console:
    mov x0, #48
    mov x1, #1080
    mov x2, #1344
    mov x3, #1168
    LOAD_U32 w4, COL_CARD
    bl fb_rect

    mov x0, #48
    mov x1, #1080
    mov x2, #1344
    mov x3, #1168
    mov w4, #3
    LOAD_U32 w5, COL_PAPER
    bl fb_rect_outline

    mov x0, #48
    mov x1, #1080
    mov x2, #1344
    mov x3, #56
    LOAD_U32 w4, COL_ORANGE
    bl fb_rect

    mov x0, #72
    mov x1, #1096
    adr x2, ui_con_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    // Render captured console lines + ANSI color + block cursor via shared helper
    mov x0, #72
    mov x1, #1154
    mov w2, #3
    mov w3, #36
    bl ui_draw_console_rows
ui_con_done:

    // 8. Bottom Lumen Accordion Tabs (y=2272..2516)
    mov x0, #48
    mov x1, #2272
    mov x2, #1344
    mov x3, #76
    LOAD_U32 w4, COL_LILAC
    bl fb_rect
    mov x0, #76
    mov x1, #2298
    adr x2, ui_tab_1
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #48
    mov x1, #2356
    mov x2, #1344
    mov x3, #76
    LOAD_U32 w4, COL_LIME
    bl fb_rect
    mov x0, #76
    mov x1, #2382
    adr x2, ui_tab_2
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #48
    mov x1, #2440
    mov x2, #1344
    mov x3, #76
    LOAD_U32 w4, COL_PAPER
    bl fb_rect
    mov x0, #76
    mov x1, #2466
    adr x2, ui_tab_3
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    // Draw active focus outline if g_ui_focus_p1 > 0
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    ldr w9, [x9]
    cbz w9, ui_blit_backbuf
    sub w9, w9, #1
    cmp w9, #5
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
    bl fb_rect_outline

    // 9. Restore real g_fb_base, blit tear-free backbuffer -> frontbuffer, and flush
ui_blit_backbuf:
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    str x25, [x9]

    adrp x10, g_fb_stride
    add x10, x10, :lo12:g_fb_stride
    ldr w10, [x10]
    adrp x11, g_fb_height
    add x11, x11, :lo12:g_fb_height
    ldr w11, [x11]
    mul x12, x10, x11                // total byte size
    mov x13, x26                     // src (backbuffer 0x59000000)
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
    bl fb_flush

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
    mov x22, #1                      // cap idx left: CAM.OPEN
    mov x23, #5                      // cap idx right: AUDIO.BEEP
    cmp w19, #2
    b.ne 1f
    LOAD_U32 w20, COL_LIME
    adr x21, ui_drw_tools
    mov x22, #0                      // SYS.INFO
    mov x23, #5
    b 2f
1:
    cmp w19, #3
    b.ne 2f
    LOAD_U32 w20, COL_PAPER
    adr x21, ui_drw_sys
    mov x22, #3                      // TEL.IDLE
    mov x23, #2                      // NET.STAT
2:
    // Left Drawer Card (y=384, h=324)
    mov x0, #48
    mov x1, #384
    mov x2, #656
    mov x3, #324
    mov w4, w20
    bl fb_rect
    mov x0, #72
    mov x1, #404
    mov x2, x21
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, x22
    bl cap_get
    cbz x0, 3f
    mov x24, x0
    mov x0, #72
    mov x1, #468
    ldr x2, [x24, #0]
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
    mov x0, #72
    mov x1, #520
    ldr x2, [x24, #8]
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text
    ldr x3, [x24, #40]
    mov x0, #72
    mov x1, #572
    adr x2, ui_lbl_calls
    bl ui_kv_dec
3:
    // Right Drawer Card (y=384, h=324)
    mov x0, #736
    mov x1, #384
    mov x2, #656
    mov x3, #324
    mov w4, w20
    bl fb_rect
    mov x0, x23
    bl cap_get
    cbz x0, 4f
    mov x24, x0
    mov x0, #760
    mov x1, #404
    ldr x2, [x24, #0]
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
    mov x0, #760
    mov x1, #468
    ldr x2, [x24, #8]
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text
    ldr x3, [x24, #40]
    mov x0, #760
    mov x1, #520
    adr x2, ui_lbl_calls
    bl ui_kv_dec
4:
    // Bottom capability bar in Row 2 (y=732, h=324, CARD + orange border)
    mov x0, #48
    mov x1, #732
    mov x2, #1344
    mov x3, #324
    LOAD_U32 w4, COL_CARD
    bl fb_rect
    mov x0, #48
    mov x1, #732
    mov x2, #1344
    mov x3, #324
    mov w4, #3
    mov w5, w20
    bl fb_rect_outline
    mov x0, #76
    mov x1, #768
    adr x2, ui_cap_last_hdr
    LOAD_U32 w3, COL_LIME
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
    bl cap_get_last
    mov x2, x0
    mov x0, #76
    mov x1, #828
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
    b ui_home_console

// ---- Screen 1: Lock Screen (3-Band Slab from docs/gui-spec.md) ----------
ui_screen_lock:
    // Top Band: orange (y=0..820)
    mov x0, #0
    mov x1, #0
    mov x2, #1440
    mov x3, #820
    LOAD_U32 w4, COL_ORANGE
    bl fb_rect
    mov x0, #64
    mov x1, #48
    adr x2, ui_top_left
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #4
    bl fb_draw_text
    mov x0, #48
    mov x1, #220
    adr x2, ui_lock_hr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #22
    bl fb_draw_text

    // Middle Band: lilac (y=820..1680)
    mov x0, #0
    mov x1, #820
    mov x2, #1440
    mov x3, #860
    LOAD_U32 w4, COL_LILAC
    bl fb_rect
    mov x0, #420
    mov x1, #980
    adr x2, ui_lock_min
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #22
    bl fb_draw_text
    mov x0, #64
    mov x1, #1540
    adr x2, ui_llm_live
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    // Bottom Band: lime (y=1680..2560)
    mov x0, #0
    mov x1, #1680
    mov x2, #1440
    mov x3, #880
    LOAD_U32 w4, COL_LIME
    bl fb_rect
    mov x0, #64
    mov x1, #1760
    adr x2, ui_lock_date
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #5
    bl fb_draw_text
    mov x0, #64
    mov x1, #1900
    adr x2, ui_lock_n1
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
    mov x0, #64
    mov x1, #1960
    adr x2, ui_lock_n2
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
    mov x0, #64
    mov x1, #2320
    mov x2, #1312
    mov x3, #112
    LOAD_U32 w4, COL_INK
    bl fb_rect
    mov x0, #190
    mov x1, #2360
    adr x2, ui_lock_open
    LOAD_U32 w3, COL_LIME
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
    b ui_blit_backbuf

// ---- Screen 2: Full Harness Workspace (docs/gui-spec.md) ----------------
ui_screen_harness:
    LOAD_U32 w0, COL_INK
    bl fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl fb_rect
    mov x0, #76
    mov x1, #84
    adr x2, ui_hws_title
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #4
    bl fb_draw_text

    // Action Execution Card (paper)
    mov x0, #48
    mov x1, #200
    mov x2, #1344
    mov x3, #520
    LOAD_U32 w4, COL_PAPER
    bl fb_rect
    movz x24, #0x5800, lsl #16
    mov x0, #80
    mov x1, #240
    adr x2, ui_hws_prm
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
    mov x0, #280
    mov x1, #240
    add x2, x24, #0x20               // SHM_PROMPT
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #80
    mov x1, #320
    add x2, x24, #0x60               // SHM_REPLY
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #4
    bl fb_draw_text

    bl cap_get_last
    mov x2, x0
    mov x0, #80
    mov x1, #420
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    // Quick Action Chips (orange, lilac, sky, lime)
    mov x0, #48
    mov x1, #780
    mov x2, #312
    mov x3, #120
    LOAD_U32 w4, COL_LIME
    bl fb_rect
    mov x0, #80
    mov x1, #824
    adr x2, ui_hws_k1
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #388
    mov x1, #780
    mov x2, #312
    mov x3, #120
    LOAD_U32 w4, COL_LILAC
    bl fb_rect
    mov x0, #420
    mov x1, #824
    adr x2, ui_hws_k2
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #728
    mov x1, #780
    mov x2, #312
    mov x3, #120
    LOAD_U32 w4, COL_SKY
    bl fb_rect
    mov x0, #760
    mov x1, #824
    adr x2, ui_hws_k3
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #1068
    mov x1, #780
    mov x2, #324
    mov x3, #120
    LOAD_U32 w4, COL_ORANGE
    bl fb_rect
    mov x0, #1100
    mov x1, #824
    adr x2, ui_hws_k4
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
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
    bl fb_draw_text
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
    bl fb_rect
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
    bl fb_clear
    mov x0, #48
    mov x1, #48
    mov x2, #1344
    mov x3, #96
    LOAD_U32 w4, COL_ORANGE
    bl fb_rect
    mov x0, #76
    mov x1, #80
    adr x2, ui_fcon_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #4
    bl fb_draw_text

    mov x0, #48
    mov x1, #164
    mov x2, #1344
    mov x3, #2240
    LOAD_U32 w4, COL_CARD
    bl fb_rect
    mov x0, #48
    mov x1, #164
    mov x2, #1344
    mov x3, #2240
    mov w4, #3
    LOAD_U32 w5, COL_PAPER
    bl fb_rect_outline

    mov x0, #76
    mov x1, #200
    mov w2, #3
    mov w3, #72
    bl ui_draw_console_rows

    mov x0, #48
    mov x1, #2436
    mov x2, #1344
    mov x3, #76
    LOAD_U32 w4, COL_LIME
    bl fb_rect
    mov x0, #76
    mov x1, #2462
    adr x2, ui_fcon_foot
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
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
    cbz w10, tap_home

    // On Lock or Harness screen, tapping unlocks / returns Home
    str wzr, [x9]
    bl fb_ui_render
    mov x0, #0
    b tap_done

tap_home:
    // Bottom Lumen tabs (y >= 2272) toggle drawers
    cmp x20, #2272
    b.lo tap_check_bars
    mov w11, #1
    cmp x20, #2352
    b.lo 1f
    mov w11, #2
    cmp x20, #2436
    b.lo 1f
    mov w11, #3
1:
    adrp x9, g_ui_drawer
    add x9, x9, :lo12:g_ui_drawer
    ldr w12, [x9]
    cmp w12, w11
    csel w11, wzr, w11, eq
    str w11, [x9]
    bl fb_ui_render
    mov x0, #7
    b tap_done

tap_check_bars:
    // Pinned AINA Harness Bar (y in 248..360) -> open Harness Workspace + status
    cmp x20, #248
    b.lo tap_miss
    cmp x20, #360
    b.hi tap_tiles
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    mov w10, #1
    str w10, [x9]
    adrp x9, g_ui_screen
    add x9, x9, :lo12:g_ui_screen
    mov w10, #2
    str w10, [x9]
    adr x0, ui_tap_p_status
    bl llm_host_query
    mov x0, #1
    b tap_done

tap_tiles:
    cmp x20, #384
    b.lo tap_miss
    cmp x20, #1056
    b.hi tap_miss
    // Determine drawer card vs CORE tile prompt
    adrp x9, g_ui_drawer
    add x9, x9, :lo12:g_ui_drawer
    ldr w12, [x9]
    cmp w12, #1
    b.eq tap_cam
    cmp w12, #3
    b.eq tap_sys_row

    cmp x19, #720
    b.hs 2f
    mov w10, #2                      // focus idx 1
    adr x0, ui_tap_p_status
    b tap_fire
2:
    mov w10, #3                      // focus idx 2
    adr x0, ui_tap_p_status
    b tap_fire
tap_cam:
    mov w10, #2
    adr x0, ui_tap_p_cam
    b tap_fire
tap_sys_row:
    cmp x19, #720
    b.hs 3f
    mov w10, #2
    adr x0, ui_tap_p_phone
    b tap_fire
3:
    mov w10, #3
    adr x0, ui_tap_p_wifi
tap_fire:
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    str w10, [x9]
    bl llm_host_query
    mov x0, #2
    b tap_done

tap_miss:
    mov x0, #-1
tap_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
ui_top_left:   .asciz "ainaos v0.1"
ui_top_right:  .asciz "MT6795  3GB  EL1"
ui_hero_sub:   .asciz "slab-metro silicon diagnostics"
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
ui_tab_1:      .asciz "CAPTURE   Camera / Audio (stub)"
ui_tab_2:      .asciz "TOOLS     Notes / Shell / AINA-FS"
ui_tab_3:      .asciz "SYSTEM    Phone / WiFi / Fingerprint"
ui_drw_cap:    .asciz "DRAWER: CAPTURE"
ui_drw_tools:  .asciz "DRAWER: TOOLS"
ui_drw_sys:    .asciz "DRAWER: SYSTEM"
ui_lbl_calls:  .asciz "CALLS: "
ui_cap_last_hdr: .asciz "LAST CAPABILITY RESULT:"
ui_lock_hr:    .asciz "12"
ui_lock_min:   .asciz "09"
ui_lock_date:  .asciz "DEC 09  TUE"
ui_lock_n1:    .asciz "KERNEL: MMU+GIC+NEON ONLINE"
ui_lock_n2:    .asciz "DAEMON: EL0 LLM + 6 CAPABILITIES"
ui_lock_open:  .asciz "PUSH THIS SLAB UP TO OPEN"
ui_hws_title:  .asciz "AINA HARNESS WORKSPACE"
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
    .word 48,  248, 1344, 112        // 0: Harness Bar
    .word 48,  384, 656,  324        // 1: Tile 1 (CORE / Left Card)
    .word 736, 384, 656,  324        // 2: Tile 2 (IRQ / Right Card)
    .word 48,  732, 656,  324        // 3: Tile 3 (MMU)
    .word 736, 732, 656,  324        // 4: Tile 4 (eMMC)
    .word 48,  2272, 1344, 76        // 5: Bottom Tab 1
ui_fcon_hdr:   .asciz "AINAOS FULL CONSOLE"
ui_fcon_foot:  .asciz "ESC/HOME: DASHBOARD   ANSI SGR + CURSOR LIVE"
