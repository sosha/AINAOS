// gui/logic/home_screen.S — āinaUI HOME screen (screen 6, Phase 3 Part B).
//
// Black canvas, āinaUI tiles (rounded gradient, AA labels/icons) under the
// tab_bar.S chrome. Boot default is this screen (set on first fb_ui_render,
// see fb_ui_logic.S). Diagnostics (screen 0) is a separate renderer in
// fb_ui_logic.S and is not touched by this file.
//
// Geometry is computed from g_fb_width/g_fb_height at render time:
//   margin 24, gap 24, tile_w = (W - 4*24) / 3                  (spec)
//   row unit_h = (avail_h - 6*24) / 7                            (fit note)
// Fit note: 6 visible row-units of square 448px tiles (incl. the 2x2 Xbox
// second row) plus a full-width Word row cannot fit 2560px under a 96px tab
// bar + 96px nav bar (needs ~2900px). Widths follow the spec formula;
// heights use 7 row-units fitted to the available height so every tile is
// on-screen. Tile table rows: 1:Phone/Camera/Photos 2:Calendar/Outlook/
// People 3:Quotes(2x1)/Music 4:Files/Github/Skype 5:Xbox(2x2)/Bing +
// Weather 6:Word(3x1 full width).

.macro LOAD32 reg, imm
    movz \reg, #(\imm & 0xFFFF)
    movk \reg, #((\imm >> 16) & 0xFFFF), lsl #16
.endm

.section .bss
.balign 4
.global g_lumen_focus
g_lumen_focus:
    .zero 4                          // keypad focus tile 0..14
.global g_lumen_focus_set
g_lumen_focus_set:
    .zero 4                          // 1 once focus shown
.global g_lumen_pressed_p1
g_lumen_pressed_p1:
    .zero 4                          // 0 = none, else pressed tile idx + 1
.balign 16
home_icon_snap:
    .zero (28 * 28 * 4)

.section .text
.align 4

// home_tile_box(w0 = idx) -> x0=x, x1=y, x2=w, x3=h  (idx clamped to table)
.global home_tile_box
.type home_tile_box, @function
home_tile_box:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    sub sp, sp, #32                      // results scratch [sp,0..24]
    mov w19, w0                          // idx
    cmp w19, #15
    b.ls 1f
    mov w19, #15
1:
    mov x0, #0
    bl gui_fb_init                       // x1 = W, w2 = H
    mov x20, x1
    mov x21, x2                          // H
    add x9, x20, #0
    mov x10, #96
    sub x9, x9, x10
    mov x10, #3
    udiv x22, x9, x10                    // tile_w = (W-96)/3
    bl lumen_tab_height                  // x0 = tab_h
    mov x25, x0                          // top offset base = tab_h + 24
    add x25, x25, #24
    mov x9, x21                          // H (no bottom nav bar: HW buttons sit below the panel)
    sub x9, x9, x25                      // avail below top
    sub x9, x9, #24                      // bottom margin
    mov x10, #144
    sub x9, x9, x10                      // minus 6 row gaps * 24
    mov x10, #7
    udiv x24, x9, x10                    // unit_h (7 row units)

    adr x10, lumen_tiles
    mov x11, #32
    mul x11, x19, x11
    add x10, x10, x11                    // entry ptr
    ldr w11, [x10, #0]                   // col
    ldr w12, [x10, #4]                   // row
    ldr w13, [x10, #8]                   // cw
    ldr w14, [x10, #12]                  // rh

    add x9, x22, #24                     // pitch_x = tile_w+24
    mul x9, x11, x9
    add x9, x9, #24
    str x9, [sp, #0]                     // x
    mul x9, x13, x22                     // cw * tile_w
    sub x10, x13, #1
    mov x11, #24
    mul x10, x10, x11
    add x9, x9, x10
    str x9, [sp, #8]                     // w
    add x9, x24, #24
    mul x9, x12, x9
    add x9, x9, x25
    str x9, [sp, #16]                    // y
    mul x9, x14, x24                     // rh * unit_h
    sub x10, x14, #1
    mov x11, #24
    mul x10, x10, x11
    add x9, x9, x10
    str x9, [sp, #24]                    // h
    ldr x0, [sp, #0]
    ldr x1, [sp, #16]
    ldr x2, [sp, #8]
    ldr x3, [sp, #24]
    add sp, sp, #32
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// home_icon_smooth(x0 = x, x1 = y, x2 = icon_id, w3 = col, w4 = scale)
// Draws the 28x28 glyph at 1x, snapshots it, restores coverage edges with a
// 50% fg/dst blend (no hard nearest-neighbour blocks), core blocks solid.
.global home_icon_smooth
.type home_icon_smooth, @function
home_icon_smooth:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #24                      // [sp,0]=base [sp,8]=stride [sp,16]=coverage
    mov x19, x0
    mov x20, x1
    mov x26, x2
    mov w21, w3
    mov x22, x4                          // scale (x-reg)

    mov x0, x19
    mov x1, x20
    mov x2, x26
    mov w3, w21
    bl gui_fb_draw_icon

    mov x0, #0
    bl gui_fb_init                       // x0=base, x3=stride
    str x0, [sp, #0]
    str x3, [sp, #8]
    mov x25, x3                          // stride
    mul x9, x20, x25
    add x9, x9, x19, lsl #2
    ldr x10, [sp, #0]
    add x9, x10, x9                      // src ptr
    adrp x27, home_icon_snap
    add x27, x27, :lo12:home_icon_snap
    mov x24, #28                         // rows left
his_snap_row:
    mov x23, #28                         // cols left
his_snap_col:
    ldr w10, [x9], #4
    str w10, [x27], #4
    subs x23, x23, #1
    b.ne his_snap_col
    mov x10, x25
    sub x10, x10, #112                   // stride - 28*4
    add x9, x9, x10
    subs x24, x24, #1
    b.ne his_snap_row

    mov x24, #0                          // sy
his_rep_row:
    cmp x24, #28
    b.hs his_done
    mov x23, #0                          // sx
his_rep_col:
    cmp x23, #28
    b.hs his_next_row
    mov x9, #28
    mul x10, x24, x9
    add x10, x10, x23                    // idx
    adrp x27, home_icon_snap
    add x27, x27, :lo12:home_icon_snap
    ldr w11, [x27, x10, lsl #2]
    mov w15, #0
    cmp w11, w21
    b.eq his_core
    cbz x23, 1f
    sub x11, x10, #1
    ldr w11, [x27, x11, lsl #2]
    cmp w11, w21
    b.eq his_edge
1:
    cmp x23, #27
    b.hs 2f
    add x11, x10, #1
    ldr w11, [x27, x11, lsl #2]
    cmp w11, w21
    b.eq his_edge
2:
    cbz x24, 3f
    sub x11, x10, #28
    ldr w11, [x27, x11, lsl #2]
    cmp w11, w21
    b.eq his_edge
3:
    cmp x24, #27
    b.hs his_none
    add x11, x10, #28
    ldr w11, [x27, x11, lsl #2]
    cmp w11, w21
    b.eq his_edge
    b his_none
his_core:
    mov w15, #2
    b his_paint
his_edge:
    mov w15, #1
his_paint:
    str w15, [sp, #16]
    mul x9, x23, x22
    add x27, x19, x9                     // px -> x27
    mul x9, x24, x22
    add x28, x20, x9                     // py -> x28
    ldr w15, [sp, #16]
    cmp w15, #2
    b.eq his_fill_core
    // edge: blend colour with dst pixel at block centre
    mov x9, x22
    lsr x9, x9, #1
    add x9, x27, x9                      // pcx
    mov x10, x22
    lsr x10, x10, #1
    add x10, x28, x10                    // pcy
    mul x11, x10, x25
    add x11, x11, x9, lsl #2
    ldr x12, [sp, #0]
    add x11, x12, x11
    ldr w0, [x11]
    mov w1, w21
    mov w2, #128
    bl fb_blend
    mov w4, w0
    b his_fill
his_fill_core:
    mov w4, w21
his_fill:
    mov x0, x27
    mov x1, x28
    mov x2, x22
    mov x3, x22
    bl gui_fb_draw_rect
his_next_col:
    add x23, x23, #1
    b his_rep_col
his_none:
    add x23, x23, #1
    b his_rep_col
his_next_row:
    add x24, x24, #1
    b his_rep_row
his_done:
    add sp, sp, #24
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
// home_render_lumen() — full HOME frame into the active (back) buffer.
.global home_render_lumen
.type home_render_lumen, @function
home_render_lumen:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    sub sp, sp, #16                      // [sp,0..1] letter, [sp,8] letter size

    mov x0, #0
    bl gui_fb_init                       // x1 = W, w2 = H
    mov x19, x1
    mov x20, x2
    LOAD32 w0, 0xFF000000
    bl gui_fb_clear
    bl tabbar_render

    adrp x9, g_lumen_tab
    add x9, x9, :lo12:g_lumen_tab
    ldr w9, [x9]
    cbnz w9, hr_coming

    mov x21, #0                          // idx
hr_loop:
    cmp x21, #16
    b.hs hr_navbar
    mov w0, w21
    bl home_tile_box                     // x0=x x1=y x2=w x3=h
    mov x22, x0
    mov x23, x1
    mov x24, x2
    mov x25, x3
    adr x26, lumen_tiles
    mov x9, #32
    mul x9, x21, x9
    add x26, x26, x9                     // entry ptr

    mov x0, x22
    mov x1, x23
    mov x2, x24
    mov x3, x25
    mov x4, #8                           // radius 8 (spec)
    LOAD32 w5, 0xFFDCA000               // accent blue #00A0DC in AABBGGRR word format (R/B swapped vs RGB hex)
    LOAD32 w6, 0xFFC08A00               // bottom #008AC0 likewise
    bl gui_fb_draw_gradient_rounded

    // Pressed state: darken the whole tile by ~20% (black at alpha 51).
    adrp x9, g_lumen_pressed_p1
    add x9, x9, :lo12:g_lumen_pressed_p1
    ldr w9, [x9]
    cbz w9, 1f
    sub w9, w9, #1
    cmp w9, w21
    b.ne 1f
    mov x0, x22
    mov x1, x23
    mov x2, x24
    mov x3, x25
    LOAD32 w4, 0xFF000000
    mov w5, #51
    bl gui_fb_blend_fill
1:
    ldr w9, [x26, #20]                   // kind
    cmp w9, #1
    b.eq hr_calendar
    cmp w9, #2
    b.eq hr_quotes
    ldr w9, [x26, #16]                   // icon id
    cmp w9, #0
    b.lt hr_letter
    mov x10, x24
    sub x10, x10, #112
    lsr x10, x10, #1
    add x0, x22, x10
    mov x10, x25
    sub x10, x10, #112
    lsr x10, x10, #1
    add x1, x23, x10
    sub x1, x1, #16
    mov x2, x9
    LOAD32 w3, 0xFFFFFFFF
    mov w4, #4
    bl home_icon_smooth
    b hr_label
hr_letter:
    ldr x10, [x26, #24]
    ldrb w9, [x10]
    strb w9, [sp, #0]
    strb wzr, [sp, #1]
    mov w9, #64
    ldr w10, [x26, #8]                   // cw
    cmp w10, #2
    b.lo 2f
    mov w9, #96
2:
    str x9, [sp, #8]
    mov x10, x24
    sub x10, x10, x9
    lsr x10, x10, #1
    add x0, x22, x10
    mov x10, x25
    ldr x11, [sp, #8]
    sub x10, x10, x11
    lsr x10, x10, #1
    add x1, x23, x10
    sub x1, x1, #16
    mov x2, sp
    LOAD32 w3, 0xFFFFFFFF
    ldr w4, [sp, #8]
    bl gui_fb_draw_text_aa
    b hr_label
hr_calendar:
    mov x10, x24
    sub x10, x10, #256
    lsr x10, x10, #1
    add x0, x22, x10
    mov x10, x25
    sub x10, x10, #128
    lsr x10, x10, #1
    add x1, x23, x10
    sub x1, x1, #16
    adr x2, lumen_cal_num
    LOAD32 w3, 0xFFFFFFFF
    mov w4, #128
    bl gui_fb_draw_text_aa
    b hr_label
hr_quotes:
    add x0, x22, #16
    add x1, x23, #24
    adr x2, lumen_quotes_body
    LOAD32 w3, 0xFFFFFFFF
    mov w4, #24
    bl gui_fb_draw_text_aa
hr_label:
    add x0, x22, #16
    add x1, x23, x25
    sub x1, x1, #48
    ldr x2, [x26, #24]
    LOAD32 w3, 0xFFFFFFFF
    mov w4, #32
    bl gui_fb_draw_text_aa

    adrp x9, g_lumen_focus_set
    add x9, x9, :lo12:g_lumen_focus_set
    ldr w9, [x9]
    cbz w9, hr_next
    adrp x9, g_lumen_focus
    add x9, x9, :lo12:g_lumen_focus
    ldr w9, [x9]
    cmp w9, w21
    b.ne hr_next
    add x0, x22, #3
    add x1, x23, #3
    sub x2, x24, #6
    sub x3, x25, #6
    mov w4, #5
    LOAD32 w5, 0xFFFFFFFF
    bl gui_fb_draw_rect_outline
hr_next:
    add x21, x21, #1
    b hr_loop

hr_coming:
    mov x9, x19
    sub x9, x9, #528
    lsr x0, x9, #1
    mov x9, x20
    sub x9, x9, #48
    lsr x1, x9, #1
    adr x2, lumen_coming
    LOAD32 w3, 0xFFFFFFFF
    mov w4, #48
    bl gui_fb_draw_text_aa

hr_navbar:
    add sp, sp, #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// home_tap(x0 = x, x1 = y) -> x0 = hit id
//   tabs 25..28, tiles 30..44, nav back 50 / windows 51 / search 52, miss -1.
// Tile taps set focus + pressed state and re-render (placeholder toast is
// the pressed/darkened tile for v0.1; no navigation).
.global home_tap
.type home_tap, @function
home_tap:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x0, x19
    mov x1, x20
    bl tabbar_hit
    cmp x0, #0
    b.lt ht_nav
    mov x21, x0                          // tab idx
    adrp x9, g_lumen_tab
    add x9, x9, :lo12:g_lumen_tab
    str w21, [x9]
    adrp x9, g_lumen_pressed_p1
    add x9, x9, :lo12:g_lumen_pressed_p1
    str wzr, [x9]
    bl fb_ui_render
    mov x0, #25
    add x0, x0, x21
    b ht_ret
ht_nav:
    b ht_tiles                           // no on-screen nav bar (HW buttons below panel); back via LONG VolDown
ht_tiles:
    mov x21, #0                          // idx
ht_tile_loop:
    cmp x21, #16
    b.hs ht_miss
    mov w0, w21
    bl home_tile_box                     // x0=x x1=y x2=w x3=h
    mov x22, x0
    cmp x19, x0
    b.lo ht_tile_next
    add x10, x0, x2
    cmp x19, x10
    b.hs ht_tile_next
    cmp x20, x1
    b.lo ht_tile_next
    add x10, x1, x3
    cmp x20, x10
    b.hs ht_tile_next
    cmp x21, #15
    b.eq ht_appdemo
    cmp x21, #14
    b.ne ht_normal
    // Stoundi tile: open the built-in LLM app (screen 12). The app owns
    // the prompt buffer and calls llm_host_query() against the resident daemon.
    adrp x9, g_lumen_focus
    add x9, x9, :lo12:g_lumen_focus
    str w21, [x9]
    adrp x9, g_lumen_focus_set
    add x9, x9, :lo12:g_lumen_focus_set
    mov w10, #1
    str w10, [x9]
    adrp x9, g_lumen_pressed_p1
    add x9, x9, :lo12:g_lumen_pressed_p1
    str wzr, [x9]
    bl llm_app_reset
    mov w0, #12
    bl ui_set_screen
    mov x0, #47
    b ht_ret
ht_appdemo:
    // AppDemo tile (#56): launch the windowed EL0 demo app by touch.
    adrp x9, g_lumen_focus
    add x9, x9, :lo12:g_lumen_focus
    str w21, [x9]
    adrp x9, g_lumen_focus_set
    add x9, x9, :lo12:g_lumen_focus_set
    mov w10, #1
    str w10, [x9]
    adrp x9, g_lumen_pressed_p1
    add x9, x9, :lo12:g_lumen_pressed_p1
    str wzr, [x9]
    adrp x0, lumen_cap_appdemo
    add x0, x0, :lo12:lumen_cap_appdemo
    mov x1, #2                         // caller class 2 = GUI tap (#142)
    bl cap_invoke                      // x0 = app pid (>0) or -errno
    cmp x0, #0
    b.gt 1f
    bl fb_ui_render                    // launch failed: show HOME as usual
    b 2f
1:                                     // launched: app window owns the screen;
                                     // do NOT re-render HOME over its composite
2:
    mov x0, #45
    b ht_ret
ht_normal:
    adrp x9, g_lumen_focus
    add x9, x9, :lo12:g_lumen_focus
    str w21, [x9]
    adrp x9, g_lumen_focus_set
    add x9, x9, :lo12:g_lumen_focus_set
    mov w10, #1
    str w10, [x9]
    add w10, w21, #1
    adrp x9, g_lumen_pressed_p1
    add x9, x9, :lo12:g_lumen_pressed_p1
    str w10, [x9]
    bl fb_ui_render
    mov x0, #30
    add x0, x0, x21
    b ht_ret
ht_tile_next:
    add x21, x21, #1
    b ht_tile_loop
ht_miss:
    adrp x9, g_lumen_pressed_p1
    add x9, x9, :lo12:g_lumen_pressed_p1
    ldr w10, [x9]
    cbz w10, ht_ret_miss
    str wzr, [x9]
    bl fb_ui_render
ht_ret_miss:
    mov x0, #-1
ht_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
.balign 4
// Tile entry (32 bytes): col, row, cw, rh, icon_id, kind, label_ptr(quad)+pad
.macro TILE col, row, cw, rh, icon, kind, label
    .word \col, \row, \cw, \rh, \icon, \kind
    .quad \label
.endm
.global lumen_tiles
lumen_tiles:
    TILE 0, 0, 1, 1, 8,  0, lumen_lbl_phone
    TILE 1, 0, 1, 1, 9,  0, lumen_lbl_camera
    TILE 2, 0, 1, 1, 10, 0, lumen_lbl_photos
    TILE 0, 1, 1, 1, -1, 1, lumen_lbl_calendar
    TILE 1, 1, 1, 1, -1, 0, lumen_lbl_outlook
    TILE 2, 1, 1, 1, -1, 0, lumen_lbl_people
    TILE 0, 2, 2, 1, -1, 2, lumen_lbl_quotes
    TILE 2, 2, 1, 1, -1, 0, lumen_lbl_music
    TILE 0, 3, 1, 1, -1, 0, lumen_lbl_files
    TILE 1, 3, 1, 1, -1, 0, lumen_lbl_github
    TILE 2, 3, 1, 1, -1, 0, lumen_lbl_skype
    TILE 0, 4, 2, 2, -1, 0, lumen_lbl_xbox
    TILE 2, 4, 1, 1, -1, 0, lumen_lbl_bing
    TILE 2, 5, 1, 1, -1, 0, lumen_lbl_weather
    TILE 0, 6, 2, 1, -1, 0, lumen_lbl_llm
    TILE 2, 6, 1, 1, -1, 0, lumen_lbl_appdemo
lumen_lbl_phone:   .asciz "Phone"
lumen_lbl_camera:  .asciz "Camera"
lumen_lbl_photos:  .asciz "Photos"
lumen_lbl_calendar:.asciz "Calendar"
lumen_lbl_outlook: .asciz "Outlook"
lumen_lbl_people:  .asciz "People"
lumen_lbl_quotes:  .asciz "Quotes"
lumen_lbl_music:   .asciz "Music"
lumen_lbl_files:   .asciz "Files"
lumen_lbl_github:  .asciz "Github"
lumen_lbl_skype:   .asciz "Skype"
lumen_lbl_xbox:    .asciz "Xbox"
lumen_lbl_bing:    .asciz "Bing"
lumen_lbl_weather: .asciz "Weather"
lumen_lbl_llm:     .asciz "Stoundi"
lumen_lbl_appdemo: .asciz "AppDemo"
lumen_cap_appdemo: .asciz "APP.DEMO"
lumen_cal_num:     .asciz "22"
lumen_quotes_body: .asciz "Words can have different inte..."
lumen_coming:      .asciz "Coming soon"
