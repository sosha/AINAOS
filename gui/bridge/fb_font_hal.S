// gui/bridge/fb_font_hal.S — Scaled 8x8 ASCII bitmap font and text/number renderers.
//
// Renders directly to g_fb_base (32-bpp little-endian RGBA8888, 0xAABBGGRR).
// Public functions:
//   fb_draw_char(x0=x, x1=y, w2=ch, w3=fg, w4=bg, w5=scale)
//   fb_draw_text(x0=x, x1=y, x2=cstr, w3=fg, w4=bg, w5=scale)
//   fb_draw_hex(x0=x, x1=y, x2=val, w3=fg, w4=bg, w5=scale, w6=digits)
//   fb_draw_dec(x0=x, x1=y, x2=val, w3=fg, w4=bg, w5=scale)
//   fb_draw_wordmark(x0=x, x1=y, w2=fg_aina, w3=fg_os) — baked Gucina
//     "ainaos" bitmap (gui/bridge/fb_wordmark_hal.S, tools/gen_fb_wordmark.py)

.section .text
.align 4

// fb_draw_char(x0 = x, x1 = y, w2 = ch, w3 = fg, w4 = bg, w5 = scale)
// bg == 0 draws transparent background (foreground pixels only).
.global fb_draw_char
.type fb_draw_char, @function
fb_draw_char:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x19, [x9]                    // x19 = fb_base
    cbz x19, char_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w20, [x9]                    // w20 = fb_width
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w21, [x9]                    // w21 = fb_height
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w22, [x9]                    // w22 = fb_stride

    cmp w5, #1
    b.hs 1f
    mov w5, #1
1:
    // Clamp printable range 0x20..0x7E
    and w2, w2, #0x7f
    cmp w2, #0x20
    b.lo 2f
    cmp w2, #0x7e
    b.ls 3f
2:
    mov w2, #0x20
3:
    sub w2, w2, #0x20
    adrp x23, fb_font_8x8
    add x23, x23, :lo12:fb_font_8x8
    add x23, x23, x2, lsl #3         // x23 = glyph[0..7]

    mov x6, #0                       // glyph row 0..7
char_row_loop:
    ldrb w24, [x23, x6]              // bitmap byte for row
    mov x7, #0                       // sy = 0..scale-1
char_sy_loop:
    mul x9, x6, x5
    add x9, x9, x7
    add x9, x1, x9                   // py = y + row*scale + sy
    cmp x9, x21
    b.hs char_sy_next

    mul x10, x9, x22
    add x10, x19, x10                // row_ptr

    mov x8, #0                       // glyph col 0..7
char_col_loop:
    mov w11, #7
    sub w11, w11, w8
    lsr w12, w24, w11
    ands w12, w12, #1
    csel w13, w3, w4, ne             // w13 = pixel color
    cbz w13, char_col_next           // transparent bg (0)

    mov x14, #0                      // sx = 0..scale-1
char_sx_loop:
    mul x15, x8, x5
    add x15, x15, x14
    add x15, x0, x15                 // px = x + col*scale + sx
    cmp x15, x20
    b.hs char_sx_next
    str w13, [x10, x15, lsl #2]
char_sx_next:
    add x14, x14, #1
    cmp x14, x5
    b.lo char_sx_loop

char_col_next:
    add x8, x8, #1
    cmp x8, #8
    b.lo char_col_loop

char_sy_next:
    add x7, x7, #1
    cmp x7, x5
    b.lo char_sy_loop

    add x6, x6, #1
    cmp x6, #8
    b.lo char_row_loop

char_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_draw_text(x0 = x, x1 = y, x2 = cstr, w3 = fg, w4 = bg, w5 = scale)
.global fb_draw_text
.type fb_draw_text, @function
fb_draw_text:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // x
    mov x20, x1                      // y
    mov x21, x2                      // str ptr
    mov w22, w3                      // fg
    mov w23, w4                      // bg
    mov w24, w5                      // scale
    cmp w24, #1
    b.hs 1f
    mov w24, #1
1:
    cbz x21, text_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w9, [x9]
text_loop:
    ldrb w2, [x21], #1
    cbz w2, text_done
    cmp x19, x9
    b.hs text_done
    mov x0, x19
    mov x1, x20
    mov w3, w22
    mov w4, w23
    mov w5, w24
    stp x9, xzr, [sp, #-16]!
    bl fb_draw_char
    ldp x9, xzr, [sp], #16
    add x19, x19, x24, lsl #3        // x += 8 * scale
    b text_loop

text_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_draw_char_aa(x0 = x, x1 = y, w2 = ch, w3 = fg, w4 = size_px)
// Anti-aliased glyph (HOME only; Diagnostics keeps blocky fb_draw_char):
// true scale = max(size_px/8, 2). Core pixels are solid fg; transparent
// pixels touching a core pixel get a 50% fg/dst edge blend. Transparent bg.
.global fb_draw_char_aa
.type fb_draw_char_aa, @function
fb_draw_char_aa:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #24                      // [sp,0]=origin_x [sp,8]=origin_y [sp,16]=coverage
    str x0, [sp, #0]
    str x1, [sp, #8]
    mov w24, w3                          // fg
    lsr w25, w4, #3                      // scale = size/8
    cmp w25, #2
    b.hs 1f
    mov w25, #2
1:
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x19, [x9]
    cbz x19, caa_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w20, [x9]
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w21, [x9]
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w22, [x9]
    and w2, w2, #0x7f
    cmp w2, #0x20
    b.lo caa_space
    cmp w2, #0x7e
    b.ls 2f
caa_space:
    mov w2, #0x20
2:
    sub w2, w2, #0x20
    adrp x23, fb_font_8x8
    add x23, x23, :lo12:fb_font_8x8
    add x23, x23, x2, lsl #3
    mov x26, #0                          // row
caa_row:
    cmp x26, #8
    b.hs caa_done
    ldrb w11, [x23, x26]                 // row byte
    mov x27, #0                          // col
caa_col:
    cmp x27, #8
    b.hs caa_next_row
    ldrb w11, [x23, x26]                 // reload row byte: paint loop below clobbers x11 (sx counter)
    // coverage (w15): 2 = core, 1 = edge, 0 = skip
    mov w15, #0
    mov w17, #7
    sub w17, w17, w27                    // shift = 7-col
    lsr w12, w11, w17
    and w12, w12, #1
    cbnz w12, caa_core
    cbz x27, 3f
    add w17, w17, #1
    lsr w12, w11, w17
    and w12, w12, #1
    cbnz w12, caa_edge
3:
    cmp x27, #7
    b.hs 4f
    mov w17, #7
    sub w17, w17, w27
    sub w17, w17, #1
    lsr w12, w11, w17
    and w12, w12, #1
    cbnz w12, caa_edge
4:
    cbz x26, 5f
    sub x13, x26, #1
    ldrb w13, [x23, x13]
    mov w17, #7
    sub w17, w17, w27
    lsr w12, w13, w17
    and w12, w12, #1
    cbnz w12, caa_edge
5:
    cmp x26, #7
    b.hs caa_none
    add x13, x26, #1
    ldrb w13, [x23, x13]
    mov w17, #7
    sub w17, w17, w27
    lsr w12, w13, w17
    and w12, w12, #1
    cbnz w12, caa_edge
    b caa_none
caa_core:
    mov w15, #2
    b caa_paint
caa_edge:
    mov w15, #1
caa_paint:
    str w15, [sp, #16]
    mov x9, #0                           // sy
caa_sy:
    cmp x9, x25
    b.hs caa_next_col
    mul x10, x26, x25                      // py = oy + row*scale + sy
    add x10, x10, x9
    ldr x12, [sp, #8]
    add x10, x10, x12
    cmp x10, x21
    b.hs caa_next_sy
    mul x13, x10, x22                      // row_ptr -> x28
    add x28, x19, x13
    mov x11, #0                          // sx
caa_sx:
    cmp x11, x25
    b.hs caa_next_sy
    mul x14, x27, x25
    add x14, x14, x11
    ldr x15, [sp, #0]
    add x14, x14, x15                    // px
    cmp x14, x20
    b.hs caa_next_sx
    ldr w15, [sp, #16]
    cmp w15, #2
    b.eq caa_store_core
    // edge: 50% blend fg with dst (inline; w11 = sx preserved)
    ldr w12, [x28, x14, lsl #2]
    lsr w13, w24, #16
    and w13, w13, #255
    lsr w14, w12, #16
    and w14, w14, #255
    add w16, w13, w14
    lsr w16, w16, #1
    lsr w13, w24, #8
    and w13, w13, #255
    lsr w14, w12, #8
    and w14, w14, #255
    add w17, w13, w14
    lsr w17, w17, #1
    and w13, w24, #255
    and w14, w12, #255
    add w18, w13, w14
    lsr w18, w18, #1
    movz w13, #0xFF00, lsl #16
    orr w13, w13, w16, lsl #16
    orr w13, w13, w17, lsl #8
    orr w13, w13, w18
    str w13, [x28, x14, lsl #2]
    b caa_next_sx
caa_store_core:
    str w24, [x28, x14, lsl #2]
caa_next_sx:
    add x11, x11, #1
    b caa_sx
caa_next_sy:
    add x9, x9, #1
    b caa_sy
caa_next_col:
    add x27, x27, #1
    b caa_col
caa_none:
    add x27, x27, #1
    b caa_col
caa_next_row:
    add x26, x26, #1
    b caa_row
caa_done:
    add sp, sp, #24
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_draw_text_aa(x0 = x, x1 = y, x2 = cstr, w3 = fg, w4 = size_px)
// AA text (HOME only). Advance = max(size/8,2)*8 per char.
.global fb_draw_text_aa
.type fb_draw_text_aa, @function
fb_draw_text_aa:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, xzr, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov w22, w3
    mov w23, w4
    cbz x21, caat_done
    lsr w25, w23, #3
    cmp w25, #2
    b.hs 1f
    mov w25, #2
1:
    lsl x25, x25, #3                     // advance per char
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w24, [x9]
caat_loop:
    ldrb w2, [x21], #1
    cbz w2, caat_done
    cmp x19, x24
    b.hs caat_done
    mov x0, x19
    mov x1, x20
    mov w3, w22
    mov w4, w23
    stp x24, xzr, [sp, #-16]!
    bl fb_draw_char_aa
    ldp x24, xzr, [sp], #16
    add x19, x19, x25
    b caat_loop
caat_done:
    ldp x25, xzr, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_draw_hex(x0 = x, x1 = y, x2 = value, w3 = fg, w4 = bg, w5 = scale, w6 = digits)
.global fb_draw_hex
.type fb_draw_hex, @function
fb_draw_hex:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #32                  // local ASCII buffer [sp, #0..31]

    cmp w6, #1
    b.hs 1f
    mov w6, #1
1:
    cmp w6, #16
    b.ls 2f
    mov w6, #16
2:
    mov w9, #'0'
    strb w9, [sp, #0]
    mov w9, #'x'
    strb w9, [sp, #1]

    add x10, sp, #2
    mov w11, w6                      // remaining digits
3:
    sub w11, w11, #1
    lsl w12, w11, #2                 // shift = idx * 4
    lsr x13, x2, x12
    and w13, w13, #0xf
    add w14, w13, #'0'
    cmp w13, #10
    b.lo 4f
    add w14, w13, #('A' - 10)
4:
    strb w14, [x10], #1
    cbnz w11, 3b
    strb wzr, [x10]

    mov x2, sp
    bl fb_draw_text

    add sp, sp, #32
    ldp x29, x30, [sp], #16
    ret

// fb_draw_dec(x0 = x, x1 = y, x2 = value, w3 = fg, w4 = bg, w5 = scale)
.global fb_draw_dec
.type fb_draw_dec, @function
fb_draw_dec:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #32

    add x9, sp, #31
    strb wzr, [x9]
    mov x10, #10
    cbnz x2, 1f
    sub x9, x9, #1
    mov w11, #'0'
    strb w11, [x9]
    b 2f
1:
    udiv x11, x2, x10
    msub x12, x11, x10, x2           // rem = val % 10
    add w12, w12, #'0'
    sub x9, x9, #1
    strb w12, [x9]
    mov x2, x11
    cbnz x2, 1b
2:
    mov x2, x9
    bl fb_draw_text

    add sp, sp, #32
    ldp x29, x30, [sp], #16
    ret

// fb_draw_wordmark(x0 = x, x1 = y, w2 = fg_aina, w3 = fg_os)
// Blits the baked Gucina "ainaos" bitmap (fb_wm_bitmap/fb_wm_dims in
// gui/bridge/fb_wordmark_hal.S): 1-bpp MSB-first rows, transparent
// background; columns left of split_x take fg_aina, the rest fg_os.
// Clipped to the framebuffer geometry. Leaf routine (no calls), so the
// entry colors in w2/w3 survive the whole blit.
.global fb_draw_wordmark
.type fb_draw_wordmark, @function
fb_draw_wordmark:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x19, [x9]                    // x19 = fb_base
    cbz x19, wm_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w20, [x9]                    // w20 = fb_width
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w21, [x9]                    // w21 = fb_height
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w22, [x9]                    // w22 = fb_stride (bytes)
    adrp x9, fb_wm_dims
    add x9, x9, :lo12:fb_wm_dims
    ldr w23, [x9, #0]                // w23 = bitmap width
    ldr w24, [x9, #4]                // w24 = bitmap height
    ldr w25, [x9, #8]                // w25 = split column
    ldr w26, [x9, #12]               // w26 = row bytes
    adrp x16, fb_wm_bitmap
    add x16, x16, :lo12:fb_wm_bitmap // x16 = bitmap base

    mov x6, #0                       // row 0..height-1
wm_row_loop:
    cmp x6, x24
    b.hs wm_done
    add x9, x1, x6                   // py = y + row
    cmp x9, x21
    b.hs wm_next_row
    mul x10, x9, x22
    add x10, x10, x19                // x10 = row_ptr
    mul x11, x6, x26
    add x11, x11, x16                // x11 = src row ptr

    mov x12, #0                      // col 0..width-1
wm_col_loop:
    cmp x12, x23
    b.hs wm_next_row
    lsr x13, x12, #3                 // byte index = col >> 3
    ldrb w14, [x11, x13]
    and x15, x12, #7
    mov w17, #7
    sub w17, w17, w15                // shift = 7 - (col & 7)
    lsr w14, w14, w17
    and w14, w14, #1
    cbz w14, wm_col_next
    add x17, x0, x12                 // px = x + col
    cmp x17, x20
    b.hs wm_col_next
    cmp x12, x25
    csel w14, w2, w3, lo             // col < split ? fg_aina : fg_os
    str w14, [x10, x17, lsl #2]
wm_col_next:
    add x12, x12, #1
    b wm_col_loop

wm_next_row:
    add x6, x6, #1
    b wm_row_loop

wm_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
.balign 8
// Standard 8x8 ASCII bitmap font (0x20 ' ' .. 0x7E '~'), MSB left.
fb_font_8x8:
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00 // 0x20 ' '
    .byte 0x18,0x3C,0x3C,0x18,0x18,0x00,0x18,0x00 // 0x21 '!'
    .byte 0x6C,0x6C,0x48,0x00,0x00,0x00,0x00,0x00 // 0x22 '"'
    .byte 0x6C,0x6C,0xFE,0x6C,0xFE,0x6C,0x6C,0x00 // 0x23 '#'
    .byte 0x18,0x7E,0xC0,0x7C,0x06,0xFC,0x18,0x00 // 0x24 '$'
    .byte 0x00,0xC6,0xCC,0x18,0x30,0x66,0xC6,0x00 // 0x25 '%'
    .byte 0x38,0x6C,0x38,0x76,0xDC,0xCC,0x76,0x00 // 0x26 '&'
    .byte 0x18,0x18,0x30,0x00,0x00,0x00,0x00,0x00 // 0x27 '''
    .byte 0x0C,0x18,0x30,0x30,0x30,0x18,0x0C,0x00 // 0x28 '('
    .byte 0x30,0x18,0x0C,0x0C,0x0C,0x18,0x30,0x00 // 0x29 ')'
    .byte 0x00,0x66,0x3C,0xFF,0x3C,0x66,0x00,0x00 // 0x2A '*'
    .byte 0x00,0x18,0x18,0x7E,0x18,0x18,0x00,0x00 // 0x2B '+'
    .byte 0x00,0x00,0x00,0x00,0x00,0x18,0x18,0x30 // 0x2C ','
    .byte 0x00,0x00,0x00,0x7E,0x00,0x00,0x00,0x00 // 0x2D '-'
    .byte 0x00,0x00,0x00,0x00,0x00,0x18,0x18,0x00 // 0x2E '.'
    .byte 0x06,0x0C,0x18,0x30,0x60,0xC0,0x80,0x00 // 0x2F '/'
    .byte 0x7C,0xC6,0xCE,0xDE,0xF6,0xE6,0x7C,0x00 // 0x30 '0'
    .byte 0x30,0x70,0x30,0x30,0x30,0x30,0xFC,0x00 // 0x31 '1'
    .byte 0x78,0xCC,0x0C,0x38,0x60,0xCC,0xFC,0x00 // 0x32 '2'
    .byte 0x78,0xCC,0x0C,0x38,0x0C,0xCC,0x78,0x00 // 0x33 '3'
    .byte 0x1C,0x3C,0x6C,0xCC,0xFE,0x0C,0x1E,0x00 // 0x34 '4'
    .byte 0xFC,0xC0,0xF8,0x0C,0x0C,0xCC,0x78,0x00 // 0x35 '5'
    .byte 0x38,0x60,0xC0,0xF8,0xCC,0xCC,0x78,0x00 // 0x36 '6'
    .byte 0xFC,0xCC,0x0C,0x18,0x30,0x30,0x30,0x00 // 0x37 '7'
    .byte 0x78,0xCC,0xCC,0x78,0xCC,0xCC,0x78,0x00 // 0x38 '8'
    .byte 0x78,0xCC,0xCC,0x7C,0x0C,0x18,0x70,0x00 // 0x39 '9'
    .byte 0x00,0x18,0x18,0x00,0x00,0x18,0x18,0x00 // 0x3A ':'
    .byte 0x00,0x18,0x18,0x00,0x00,0x18,0x18,0x30 // 0x3B ';'
    .byte 0x0C,0x18,0x30,0x60,0x30,0x18,0x0C,0x00 // 0x3C '<'
    .byte 0x00,0x00,0x7E,0x00,0x00,0x7E,0x00,0x00 // 0x3D '='
    .byte 0x60,0x30,0x18,0x0C,0x18,0x30,0x60,0x00 // 0x3E '>'
    .byte 0x78,0xCC,0x0C,0x18,0x30,0x00,0x30,0x00 // 0x3F '?'
    .byte 0x7C,0xC6,0xDE,0xDE,0xDE,0xC0,0x78,0x00 // 0x40 '@'
    .byte 0x30,0x78,0xCC,0xCC,0xFC,0xCC,0xCC,0x00 // 0x41 'A'
    .byte 0xFC,0x66,0x66,0x7C,0x66,0x66,0xFC,0x00 // 0x42 'B'
    .byte 0x3C,0x66,0xC0,0xC0,0xC0,0x66,0x3C,0x00 // 0x43 'C'
    .byte 0xF8,0x6C,0x66,0x66,0x66,0x6C,0xF8,0x00 // 0x44 'D'
    .byte 0xFE,0x62,0x68,0x78,0x68,0x62,0xFE,0x00 // 0x45 'E'
    .byte 0xFE,0x62,0x68,0x78,0x68,0x60,0xF0,0x00 // 0x46 'F'
    .byte 0x3C,0x66,0xC0,0xC0,0xCE,0x66,0x3E,0x00 // 0x47 'G'
    .byte 0xCC,0xCC,0xCC,0xFC,0xCC,0xCC,0xCC,0x00 // 0x48 'H'
    .byte 0x78,0x30,0x30,0x30,0x30,0x30,0x78,0x00 // 0x49 'I'
    .byte 0x1E,0x0C,0x0C,0x0C,0xCC,0xCC,0x78,0x00 // 0x4A 'J'
    .byte 0xE6,0x66,0x6C,0x78,0x6C,0x66,0xE6,0x00 // 0x4B 'K'
    .byte 0xF0,0x60,0x60,0x60,0x62,0x66,0xFE,0x00 // 0x4C 'L'
    .byte 0xC6,0xEE,0xFE,0xFE,0xD6,0xC6,0xC6,0x00 // 0x4D 'M'
    .byte 0xC6,0xE6,0xF6,0xDE,0xCE,0xC6,0xC6,0x00 // 0x4E 'N'
    .byte 0x38,0x6C,0xC6,0xC6,0xC6,0x6C,0x38,0x00 // 0x4F 'O'
    .byte 0xFC,0x66,0x66,0x7C,0x60,0x60,0xF0,0x00 // 0x50 'P'
    .byte 0x78,0xCC,0xCC,0xCC,0xDC,0x78,0x1C,0x00 // 0x51 'Q'
    .byte 0xFC,0x66,0x66,0x7C,0x6C,0x66,0xE6,0x00 // 0x52 'R'
    .byte 0x78,0xCC,0xE0,0x70,0x1C,0xCC,0x78,0x00 // 0x53 'S'
    .byte 0xFC,0xB4,0x30,0x30,0x30,0x30,0x78,0x00 // 0x54 'T'
    .byte 0xCC,0xCC,0xCC,0xCC,0xCC,0xCC,0xFC,0x00 // 0x55 'U'
    .byte 0xCC,0xCC,0xCC,0xCC,0xCC,0x78,0x30,0x00 // 0x56 'V'
    .byte 0xC6,0xC6,0xC6,0xD6,0xFE,0xEE,0xC6,0x00 // 0x57 'W'
    .byte 0xC6,0xC6,0x6C,0x38,0x6C,0xC6,0xC6,0x00 // 0x58 'X'
    .byte 0xCC,0xCC,0xCC,0x78,0x30,0x30,0x78,0x00 // 0x59 'Y'
    .byte 0xFE,0xC6,0x8C,0x18,0x32,0x66,0xFE,0x00 // 0x5A 'Z'
    .byte 0x3C,0x30,0x30,0x30,0x30,0x30,0x3C,0x00 // 0x5B '['
    .byte 0xC0,0x60,0x30,0x18,0x0C,0x06,0x02,0x00 // 0x5C '\'
    .byte 0x3C,0x0C,0x0C,0x0C,0x0C,0x0C,0x3C,0x00 // 0x5D ']'
    .byte 0x10,0x38,0x6C,0xC6,0x00,0x00,0x00,0x00 // 0x5E '^'
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0xFF // 0x5F '_'
    .byte 0x30,0x18,0x0C,0x00,0x00,0x00,0x00,0x00 // 0x60 '`'
    .byte 0x00,0x00,0x78,0x0C,0x7C,0xCC,0x76,0x00 // 0x61 'a'
    .byte 0xE0,0x60,0x7C,0x66,0x66,0x66,0xDC,0x00 // 0x62 'b'
    .byte 0x00,0x00,0x78,0xCC,0xC0,0xCC,0x78,0x00 // 0x63 'c'
    .byte 0x1C,0x0C,0x7C,0xCC,0xCC,0xCC,0x76,0x00 // 0x64 'd'
    .byte 0x00,0x00,0x78,0xCC,0xFC,0xC0,0x78,0x00 // 0x65 'e'
    .byte 0x38,0x6C,0x60,0xF0,0x60,0x60,0xF0,0x00 // 0x66 'f'
    .byte 0x00,0x00,0x76,0xCC,0xCC,0x7C,0x0C,0xF8 // 0x67 'g'
    .byte 0xE0,0x60,0x6C,0x76,0x66,0x66,0xE6,0x00 // 0x68 'h'
    .byte 0x18,0x00,0x38,0x18,0x18,0x18,0x3C,0x00 // 0x69 'i'
    .byte 0x0C,0x00,0x1C,0x0C,0x0C,0xCC,0xCC,0x78 // 0x6A 'j'
    .byte 0xE0,0x60,0x66,0x6C,0x78,0x6C,0xE6,0x00 // 0x6B 'k'
    .byte 0x38,0x18,0x18,0x18,0x18,0x18,0x3C,0x00 // 0x6C 'l'
    .byte 0x00,0x00,0xCC,0xFE,0xFE,0xD6,0xC6,0x00 // 0x6D 'm'
    .byte 0x00,0x00,0xF8,0xCC,0xCC,0xCC,0xCC,0x00 // 0x6E 'n'
    .byte 0x00,0x00,0x78,0xCC,0xCC,0xCC,0x78,0x00 // 0x6F 'o'
    .byte 0x00,0x00,0xDC,0x66,0x66,0x7C,0x60,0xF0 // 0x70 'p'
    .byte 0x00,0x00,0x76,0xCC,0xCC,0x7C,0x0C,0x1E // 0x71 'q'
    .byte 0x00,0x00,0xDC,0x76,0x66,0x60,0xF0,0x00 // 0x72 'r'
    .byte 0x00,0x00,0x7C,0xC0,0x78,0x0C,0xF8,0x00 // 0x73 's'
    .byte 0x10,0x30,0xFC,0x30,0x30,0x34,0x18,0x00 // 0x74 't'
    .byte 0x00,0x00,0xCC,0xCC,0xCC,0xCC,0x76,0x00 // 0x75 'u'
    .byte 0x00,0x00,0xCC,0xCC,0xCC,0x78,0x30,0x00 // 0x76 'v'
    .byte 0x00,0x00,0xC6,0xD6,0xFE,0xFE,0x6C,0x00 // 0x77 'w'
    .byte 0x00,0x00,0xC6,0x6C,0x38,0x6C,0xC6,0x00 // 0x78 'x'
    .byte 0x00,0x00,0xCC,0xCC,0xCC,0x7C,0x0C,0xF8 // 0x79 'y'
    .byte 0x00,0x00,0xFC,0x98,0x30,0x64,0xFC,0x00 // 0x7A 'z'
    .byte 0x1C,0x30,0x30,0xE0,0x30,0x30,0x1C,0x00 // 0x7B '{'
    .byte 0x18,0x18,0x18,0x00,0x18,0x18,0x18,0x00 // 0x7C '|'
    .byte 0xE0,0x30,0x30,0x1C,0x30,0x30,0xE0,0x00 // 0x7D '}'
    .byte 0x76,0xDC,0x00,0x00,0x00,0x00,0x00,0x00 // 0x7E '~'
