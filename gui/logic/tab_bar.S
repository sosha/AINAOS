// gui/logic/tab_bar.S — Lumen tab bar + bottom nav bar for HOME (Phase 3).
//
// Screen 6 (Lumen HOME) chrome, split from home_screen.S: the top tab bar
// ([ Home | Apps | People | Settings ], active = white + accent underline)
// and the bottom nav bar ([ Back | Windows | Search ] glyphs). All geometry
// derives from g_fb_width/g_fb_height via gui_fb_init — no immediates for
// panel size. Diagnostics (screen 0) does not use this file at all.

.macro LOAD32 reg, imm
    movz \reg, #(\imm & 0xFFFF)
    movk \reg, #((\imm >> 16) & 0xFFFF), lsl #16
.endm

.section .bss
.balign 4
.global g_lumen_tab
g_lumen_tab:
    .zero 4                          // active HOME tab 0..3 (0 = Home)

.section .text
.align 4

// lumen_tab_height() -> x0 = bar height = height * 3 / 80 (0.0375 * H)
.global lumen_tab_height
.type lumen_tab_height, @function
lumen_tab_height:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #0
    bl gui_fb_init                   // x1 = width, w2 = height
    mov x0, x2
    mov x9, #3
    mul x0, x0, x9
    mov x9, #80
    udiv x0, x0, x9
    ldp x29, x30, [sp], #16
    ret

// tabbar_render() — draw the translucent tab bar over the active backbuffer.
.global tabbar_render
.type tabbar_render, @function
tabbar_render:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    mov x0, #0
    bl gui_fb_init                   // x1 = W, w2 = H
    mov x19, x1
    mov x20, x2
    mov x0, x20
    mov x9, #3
    mul x21, x0, x9
    mov x9, #80
    udiv x21, x21, x9                // x21 = tab_h

    // Translucent bar: #0A0A0A at alpha 220 over the black canvas.
    mov x0, #0
    mov x1, #0
    mov x2, x19
    mov x3, x21
    LOAD32 w4, 0xFF0A0A0A
    mov w5, #220
    bl gui_fb_blend_fill
    // Bottom 1px rule.
    mov x0, #0
    sub x1, x21, #1
    mov x2, x19
    mov x3, #1
    LOAD32 w4, 0xFF222222
    bl gui_fb_draw_rect

    adrp x9, g_lumen_tab
    add x9, x9, :lo12:g_lumen_tab
    ldr w26, [x9]                    // active tab
    mov x22, #0                      // idx
    mov x23, #24                     // cursor x
tb_loop:
    cmp x22, #4
    b.hs tb_done
    adr x10, lumen_tab_labels
    lsl x11, x22, #3
    ldr x12, [x10, x11]              // label ptr
    adr x10, lumen_tab_lens
    ldr w13, [x10, x22, lsl #2]      // label len
    mov x25, x13
    mov x9, #48
    mul x25, x25, x9                 // label_w = len * 48 (AA size 48 advance)
    mov x0, x23
    sub x1, x21, #48
    lsr x1, x1, #1                   // y = (tab_h-48)/2
    mov x2, x12
    cmp w22, w26
    b.ne 1f
    LOAD32 w3, 0xFFFFFFFF
    b 2f
1:
    LOAD32 w3, 0xFF888888
2:
    mov w4, #48
    bl gui_fb_draw_text_aa
    cmp w22, w26
    b.ne 3f
    mov x0, x23
    sub x1, x21, #4
    mov x2, x25
    mov x3, #4
    LOAD32 w4, 0xFF00A0DC
    bl gui_fb_draw_rect
3:
    add x23, x23, x25
    add x23, x23, #40
    add x22, x22, #1
    b tb_loop
tb_done:
    // Top-right: static clock + battery outline.
    sub x0, x19, #280
    sub x1, x21, #32
    lsr x1, x1, #1
    adr x2, lumen_time_str
    LOAD32 w3, 0xFFFFFFFF
    mov w4, #32
    bl gui_fb_draw_text_aa
    sub x0, x19, #96
    sub x1, x21, #28
    lsr x1, x1, #1
    mov x2, #6                       // battery glyph
    LOAD32 w3, 0xFFFFFFFF
    bl gui_fb_draw_icon

    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// tabbar_hit(x0 = x, x1 = y) -> x0 = tab index 0..3, or -1 (miss / below bar)
.global tabbar_hit
.type tabbar_hit, @function
tabbar_hit:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    bl lumen_tab_height
    mov x21, x0                      // tab_h
    cmp x20, x21
    b.hs tbh_miss
    mov x22, #24                     // cursor x
    mov x9, #0                       // idx
tbh_loop:
    cmp x9, #4
    b.hs tbh_miss
    adr x10, lumen_tab_lens
    ldr w11, [x10, x9, lsl #2]
    mov x12, x11
    mov x13, #48
    mul x12, x12, x13                // label_w
    cmp x19, x22
    b.lo tbh_next
    add x10, x22, x12
    cmp x19, x10
    b.lo tbh_found
tbh_next:
    add x22, x22, x12
    add x22, x22, #40
    add x9, x9, #1
    b tbh_loop
tbh_found:
    mov x0, x9
    b tbh_ret
tbh_miss:
    mov x0, #-1
tbh_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// navbar_render() — bottom nav bar: black ground, top rule, 3 glyphs.
.global navbar_render
.type navbar_render, @function
navbar_render:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    mov x0, #0
    bl gui_fb_init
    mov x19, x1                      // W
    mov x20, x2                      // H
    bl lumen_tab_height
    mov x21, x0                      // nav_h (same proportion as tab bar)
    sub x22, x20, x21                // y0
    mov x0, #0
    mov x1, x22
    mov x2, x19
    mov x3, x21
    LOAD32 w4, 0xFF000000
    bl gui_fb_draw_rect
    mov x0, #0
    mov x1, x22
    mov x2, x19
    mov x3, #1
    LOAD32 w4, 0xFF222222
    bl gui_fb_draw_rect

    // Centres: W/6, W/2, 5W/6 ; cy = y0 + nav_h/2
    mov x23, x19
    mov x9, #6
    udiv x23, x23, x9                // c1
    lsr x24, x19, #1                 // c2
    mov x25, x19
    mov x9, #6
    mov x10, #5
    mul x25, x25, x10
    udiv x25, x25, x9                // c3 = 5W/6
    mov x26, x21
    lsr x26, x26, #1
    add x26, x26, x22                // cy = y0 + nav_h/2

    // Back chevron "<" at c1: two diagonal arms of 10x6 blocks.
    mov x0, x23
    add x0, x0, #18
    sub x1, x26, #30
    mov x2, #12
    mov x3, #7
    LOAD32 w4, 0xFFFFFFFF
    bl gui_fb_draw_rect
    mov x0, x23
    add x0, x0, #8
    sub x1, x26, #22
    mov x2, #12
    mov x3, #7
    LOAD32 w4, 0xFFFFFFFF
    bl gui_fb_draw_rect
    mov x0, x23
    sub x0, x0, #2
    sub x1, x26, #14
    mov x2, #12
    mov x3, #7
    LOAD32 w4, 0xFFFFFFFF
    bl gui_fb_draw_rect
    mov x0, x23
    sub x0, x0, #12
    sub x1, x26, #6
    mov x2, #12
    mov x3, #7
    LOAD32 w4, 0xFFFFFFFF
    bl gui_fb_draw_rect
    mov x0, x23
    sub x0, x0, #2
    add x1, x26, #8
    mov x2, #12
    mov x3, #7
    LOAD32 w4, 0xFFFFFFFF
    bl gui_fb_draw_rect
    mov x0, x23
    add x0, x0, #8
    add x1, x26, #16
    mov x2, #12
    mov x3, #7
    LOAD32 w4, 0xFFFFFFFF
    bl gui_fb_draw_rect
    mov x0, x23
    add x0, x0, #18
    add x1, x26, #24
    mov x2, #12
    mov x3, #7
    LOAD32 w4, 0xFFFFFFFF
    bl gui_fb_draw_rect

    // Windows logo at c2: four outlined panes.
    sub x0, x24, #26
    sub x1, x26, #26
    mov x2, #22
    mov x3, #22
    mov w4, #3
    LOAD32 w5, 0xFFFFFFFF
    bl gui_fb_draw_rect_outline
    add x0, x24, #4
    sub x1, x26, #26
    mov x2, #22
    mov x3, #22
    mov w4, #3
    LOAD32 w5, 0xFFFFFFFF
    bl gui_fb_draw_rect_outline
    sub x0, x24, #26
    add x1, x26, #4
    mov x2, #22
    mov x3, #22
    mov w4, #3
    LOAD32 w5, 0xFFFFFFFF
    bl gui_fb_draw_rect_outline
    add x0, x24, #4
    add x1, x26, #4
    mov x2, #22
    mov x3, #22
    mov w4, #3
    LOAD32 w5, 0xFFFFFFFF
    bl gui_fb_draw_rect_outline

    // Search at c3: ring outline + handle.
    sub x0, x25, #22
    sub x1, x26, #22
    mov x2, #36
    mov x3, #36
    mov w4, #4
    LOAD32 w5, 0xFFFFFFFF
    bl gui_fb_draw_rect_outline
    add x0, x25, #14
    add x1, x26, #14
    mov x2, #18
    mov x3, #6
    LOAD32 w4, 0xFFFFFFFF
    bl gui_fb_draw_rect
    add x0, x25, #22
    add x1, x26, #20
    mov x2, #18
    mov x3, #6
    LOAD32 w4, 0xFFFFFFFF
    bl gui_fb_draw_rect

    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// navbar_hit(x0 = x, x1 = y) -> x0 = 50 (back) / 51 (windows) / 52 (search), -1 miss
.global navbar_hit
.type navbar_hit, @function
navbar_hit:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x0, #0
    bl gui_fb_init                   // x1 = W, w2 = H
    mov x9, x2
    mov x10, #3
    mul x9, x9, x10
    mov x10, #80
    udiv x9, x9, x10                 // nav_h
    sub x9, x2, x9                   // y0 = H - nav_h (x2 still H)
    cmp x20, x9
    b.lo nbh_miss
    mov x10, x1
    mov x11, #3
    udiv x10, x10, x11               // W/3
    cmp x19, x10
    b.lo nbh_back
    add x10, x10, x10
    cmp x19, x10
    b.lo nbh_win
    mov x0, #52
    b nbh_ret
nbh_back:
    mov x0, #50
    b nbh_ret
nbh_win:
    mov x0, #51
    b nbh_ret
nbh_miss:
    mov x0, #-1
nbh_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
lumen_tab_labels:
    .quad lumen_tab_home, lumen_tab_apps, lumen_tab_people, lumen_tab_settings
lumen_tab_lens:
    .word 4, 4, 6, 8
lumen_tab_home:     .asciz "Home"
lumen_tab_apps:     .asciz "Apps"
lumen_tab_people:   .asciz "People"
lumen_tab_settings: .asciz "Settings"
lumen_time_str:     .asciz "12:00"
