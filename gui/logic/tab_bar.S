// gui/logic/tab_bar.S — āinaUI tab bar for HOME (Phase 3).
//
// Screen 6 (āinaUI HOME) chrome, split from home_screen.S: the top tab bar
// ([ Home | Apps | People | Settings ], active = white + accent underline).
// All geometry derives from g_fb_width/g_fb_height via gui_fb_init — no
// immediates for panel size. Diagnostics (screen 0) does not use this file.

.macro LOAD32 reg, imm
    movz \reg, #(\imm & 0xFFFF)
    movk \reg, #((\imm >> 16) & 0xFFFF), lsl #16
.endm

.section .bss
.balign 4
.global g_lumen_tab
g_lumen_tab:
    .zero 4                          // active HOME tab 0..3 (0 = Home)
.global ui_clock_buf
ui_clock_buf:
    .zero 16                         // clock buffer "HH:MM" + NUL (bitmap digits)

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
    LOAD32 w4, 0xFFDCA000               // accent blue, AABBGGRR (see home_screen.S)
    bl gui_fb_draw_rect
3:
    add x23, x23, x25
    add x23, x23, #40
    add x22, x22, #1
    b tb_loop
tb_done:
    // Top-right: live clock + battery outline + level fill.
    // Live HH:MM from clock_now_sod into ui_clock_buf (bitmap digits).
    bl clock_now_sod                 // x0 = seconds-of-day (0..86399)
    mov x9, #60
    udiv x22, x0, x9                 // total minutes since midnight
    udiv x23, x22, x9                // hh
    msub x24, x23, x9, x22           // mm = total - hh*60
    adrp x25, ui_clock_buf
    add x25, x25, :lo12:ui_clock_buf
    // Format hh (2 digits)
    mov w0, w23
    mov x1, x25
    bl fmt2dec
    mov x25, x1                      // x1 advanced by 2
    mov w9, #':'
    strb w9, [x25], #1
    // Format mm (2 digits)
    mov w0, w24
    mov x1, x25
    bl fmt2dec
    mov x25, x1
    strb wzr, [x25]                  // null terminator
    // Draw clock text (COL_HOME_MUTED, scale 3).
    sub x0, x19, #280                 // clock x = W - 280
    sub x1, x21, #32                  // clock y = tab_h - 32
    lsr x1, x1, #1                    // center vertically
    adrp x2, ui_clock_buf
    add x2, x2, :lo12:ui_clock_buf
    LOAD32 w3, 0xFF8A8A8A            // muted grey
    mov w4, #24                       // size_px 24 -> scale 3 (AA text)
    bl gui_fb_draw_text_aa
    // Draw battery outline glyph + live level fill.
    sub x0, x19, #96                  // battery x = W - 96
    sub x1, x21, #28                  // battery y = tab_h - 28
    lsr x1, x1, #1                    // y = (tab_h - 28) / 2 (center vertically)
    mov x2, #6                        // battery glyph
    LOAD32 w3, 0xFFFFFFFF
    bl gui_fb_draw_icon
    bl battery_mv                     // x0 = mV or -errno
    cmp x0, #0
    b.lt tb_batt_done                 // unknown level: outline only
    bl battery_pct                    // w0 = 0..100
    cmp w0, #100
    b.ls 1f
    mov w0, #100
1:
    mov x9, #20
    mul x10, x0, x9
    mov x9, #100
    udiv x10, x10, x9                // w = pct*20/100
    cbz x10, tb_batt_done
    // interior rect: x+2, y+9, w = pct*20/100, h = 10
    mov x0, x19
    sub x0, x0, #94                   // interior x = W - 94
    add x1, x1, #9                    // interior y = battery_y + 9
    mov x2, x10                       // w
    mov x3, #10                       // h
    LOAD32 w4, 0xFF8A8A8A
    bl gui_fb_draw_rect
tb_batt_done:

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

// fmt2dec(w0 = value 0..99, x1 = output ptr)
// writes two ASCII digits at [x1] and [x1+1], advances x1 by 2.
.global fmt2dec
.type fmt2dec, @function
fmt2dec:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x9, #10
    udiv w2, w0, w9              // tens digit
    msub w3, w2, w0, w9         // ones digit (w3 = w0 - w2*10)
    add x2, x2, #48               // tens + '0'
    add x3, x3, #48               // ones + '0'
    strb w2, [x1], #1
    strb w3, [x1], #1
    ldp x29, x30, [sp], #16
    ret

// (Bottom nav bar removed: the panel has hardware buttons below it;
// āinaUI tiles use the full height. Back = LONG VolDown -> Diagnostics.)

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
