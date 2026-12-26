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

// ttf_put_glyph(x0 = pen_x (int), x1 = baseline_y, w2 = codepoint,
//               w3 = fg, w4 = bg, w5 = pixel_size(em px), x6 = clip_right)
//   -> x0 = 0 drawn (or empty glyph) / -1 render failure (nothing drawn).
//   Preserves x19-x28; clobbers d0-d7.
.type ttf_put_glyph, @function
ttf_put_glyph:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                      // pen x
    mov x20, x1                      // baseline y
    mov w21, w3                      // fg
    mov w22, w4                      // bg
    mov x23, x6                      // exclusive right clip (0 = none)
    mov w0, w2                       // codepoint (fb_ttf_render arg0)
    mov w1, w5                       // pixel size em px (arg1)
    adrp x2, ttf_img
    add x2, x2, :lo12:ttf_img
    mov x3, #(256 * 256)
    bl fb_ttf_render
    cmn x0, #1
    b.eq tpg_fail
    adrp x9, g_ttf_w
    add x9, x9, :lo12:g_ttf_w
    ldr w9, [x9]
    cbz w9, tpg_ok                   // empty glyph (space): advance only
    adrp x10, g_ttf_bearing
    add x10, x10, :lo12:g_ttf_bearing
    ldrsw x10, [x10]                 // signed bearing (e.g. 'j' is negative)
    add x0, x19, x10                 // draw x = pen + bearing
    adrp x11, g_ttf_top
    add x11, x11, :lo12:g_ttf_top
    ldr w11, [x11]
    sub x1, x20, x11                 // draw y = baseline - top
    adrp x2, ttf_img
    add x2, x2, :lo12:ttf_img
    adrp x12, g_ttf_w
    add x12, x12, :lo12:g_ttf_w
    ldr w3, [x12]
    adrp x12, g_ttf_h
    add x12, x12, :lo12:g_ttf_h
    ldr w4, [x12]
    mov w5, w21
    mov w6, w22
    mov x7, x23
    stp x19, x20, [sp, #-16]!
    bl ttf_blit_alpha
    ldp x19, x20, [sp], #16
tpg_ok:
    mov x0, xzr
    b tpg_ret
tpg_fail:
    mov x0, #-1
tpg_ret:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_clamp_cp(w0 = codepoint) -> w0 = cp if 0x20..0xFF (except 0x7F), else space
// Leaf; clobbers flags only. (Subset font covers U+0020..U+00FF, #154.)
.type ttf_clamp_cp, @function
ttf_clamp_cp:
    cmp w0, #0x20
    b.lo 1f
    cmp w0, #0xFF
    b.hi 1f
    cmp w0, #0x7F
    b.eq 1f
    ret
1:
    mov w0, #0x20
    ret

// ttf_utf8_decode(x0 = ptr) -> w1 = codepoint, x0 = next ptr (#154)
// (cp in w1, not w0: w0 would zero-extend over the x0 pointer!)
// Decodes one UTF-8 sequence (ASCII fast path). Valid 2-byte seqs
// (C2..DF + continuation) yield their codepoint; 3/4-byte seqs are
// consumed whole (valid continuations) but yield the space fallback
// (outside the subset font); stray continuations, overlong leads
// (C0/C1), invalid leads (F5..FF) and truncated sequences yield
// space after consuming the lead byte only. Final cp is clamped
// like ttf_clamp_cp (<0x20, ==0x7F, >0xFF -> space). Caller must
// guarantee a NUL-terminated string (peek for NUL before calling).
// Leaf; clobbers x9-x12.
.global ttf_utf8_decode
.type ttf_utf8_decode, @function
ttf_utf8_decode:
    ldrb w9, [x0]                    // b0
    cmp w9, #0x80
    b.lo u8_one                      // ASCII (incl. NUL/control)
    cmp w9, #0xC2
    b.lo u8_bad                      // 80..BF stray continuation, C0/C1 overlong
    cmp w9, #0xE0
    b.lo u8_two                      // C2..DF: 2-byte
    cmp w9, #0xF0
    b.lo u8_skip                     // E0..EF: 3-byte (fallback cp)
    cmp w9, #0xF5
    b.hs u8_bad                      // F5..FF invalid lead
    // F0..F4: 4-byte (fallback cp)
u8_skip:
    mov w12, #2                      // expected continuations (3 for 4-byte)
    cmp w9, #0xF0
    b.lo u8_sk_loop
    mov w12, #3
u8_sk_loop:
    add x0, x0, #1                   // consume lead / continuation
    cbz w12, u8_fallback
    ldrb w10, [x0]
    cmp w10, #0x80
    b.lo u8_fallback                 // truncated: stop consuming
    cmp w10, #0xC0
    b.hs u8_fallback                 // not a continuation: stop
    sub w12, w12, #1
    b u8_sk_loop
u8_two:
    ldrb w10, [x0, #1]               // b1 (NUL-safe: strings are terminated)
    cmp w10, #0x80
    b.lo u8_bad
    cmp w10, #0xC0
    b.hs u8_bad
    and w11, w9, #0x1F
    and w10, w10, #0x3F
    lsl w11, w11, #6
    orr w10, w11, w10                // cp = ((b0&1F)<<6)|(b1&3F)
    add x0, x0, #2
    b u8_clamp
u8_one:
    mov w10, w9
    add x0, x0, #1
    b u8_clamp
u8_bad:
    add x0, x0, #1                   // consume lead byte only
u8_fallback:
    mov w1, #0x20
    ret
u8_clamp:
    cmp w10, #0x20
    b.lo u8_fb2
    cmp w10, #0xFF
    b.hi u8_fb2
    cmp w10, #0x7F
    b.eq u8_fb2
    mov w1, w10
    ret
u8_fb2:
    mov w1, #0x20
    ret

// ttf_em_px(w0 = dstcell) -> w0 = em px = max(dstcell*44/48, 6). Leaf.
.type ttf_em_px, @function
ttf_em_px:
    mov x9, x0
    mov x10, #44
    mul x9, x9, x10
    mov x10, #48
    udiv x9, x9, x10
    cmp x9, #6
    b.hs 1f
    mov x9, #6
1:
    mov w0, w9
    ret

// ttf_baseline(x0 = y, w1 = dstcell) -> x0 = y + dstcell*38/48. Leaf.
.type ttf_baseline, @function
ttf_baseline:
    mov x9, x1
    mov x10, #38
    mul x9, x9, x10
    mov x10, #48
    udiv x9, x9, x10
    add x0, x0, x9
    ret

// ttf_measure(x0 = cstr, w1 = dstcell) -> x0 = width px (#150)
// NUL-terminated wrapper over ttf_measure_n (scan for end first).
.type ttf_measure, @function
ttf_measure:
    mov w2, w1                       // dstcell -> arg2 (x1 scan clobbers w1)
    mov x1, x0
1:  ldrb w9, [x1]
    cbz w9, 2f
    add x1, x1, #1
    b 1b
2:  b ttf_measure_n

// ttf_measure_n(x0 = str, x1 = end, w2 = dstcell) -> x0 = width px
// Sums genuine advances (ttf_hor_metrics, no rasterization) plus
// kern pairs (fb_ttf_kern), mirroring the draw loops' pen model:
// UTF-8 decode, kern before each glyph after the first, em-px
// fallback advance for unmappable/failed glyphs. Returns
// floor(total) px (pen is a double in the draw loops; the integer
// part is what layout/centering consumes). Preserves x19-x28, d8/d9.
.type ttf_measure_n, @function
ttf_measure_n:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp d8, d9, [sp, #-16]!
    sub sp, sp, #16                  // [sp] = tabw px (#155; 0 = fallback)
    mov x19, x0                      // str ptr
    mov x25, x1                      // end (exclusive)
    mov w20, w2                      // dstcell
    bl fb_ttf_lazy
    cmn x0, #1
    b.eq tm_zero
    mov w0, w20
    bl ttf_em_px
    mov w21, w0                      // px (em)
    scvtf d9, w21
    adrp x9, g_ttf_upem
    add x9, x9, :lo12:g_ttf_upem
    ldr w10, [x9]
    scvtf d0, w10
    fdiv d9, d9, d0                  // d9 = sx = px/upem
    mov w0, #0x20
    bl fb_ttf_lookup
    cmp x0, #0
    b.lt tm_tabw0
    bl ttf_hor_metrics               // x0 = space advance units
    cmn x0, #1
    b.eq tm_tabw0
    scvtf d0, x0
    fmul d0, d0, d9                  // spacew px
    fmov d1, #8.0
    fmul d0, d0, d1                  // tabw = 8 spaces
    str d0, [sp, #0]
    b tm_tabw_done
tm_tabw0:
    str xzr, [sp, #0]
tm_tabw_done:
    fmov d8, xzr                     // pen (total advance px)
    mov w22, wzr                     // prev glyph
tm_loop:
    cmp x19, x25
    b.hs tm_done
    ldrb w9, [x19]
    cmp w9, #9                       // '\t': jump to next tab stop (#155)
    b.eq tm_tab
    mov x0, x19
    bl ttf_utf8_decode
    mov x19, x0
    mov w23, w1                      // cp
    mov w0, w23
    bl fb_ttf_lookup
    cmp x0, #0
    b.lt tm_advpx
    mov w24, w0                      // glyph
    cbz w22, tm_nokern
    mov w0, w22
    mov w1, w24
    mov w2, w21
    bl fb_ttf_kern                   // d0 = kern px
    fadd d8, d8, d0
tm_nokern:
    mov w0, w24
    bl ttf_hor_metrics               // x0 = advance units / -1
    cmn x0, #1
    b.eq tm_advpx
    scvtf d0, x0
    fmul d0, d0, d9                  // advance px
    fadd d8, d8, d0
    mov w22, w24
    b tm_loop
tm_advpx:
    scvtf d0, w21
    fadd d8, d8, d0
    mov w22, wzr
    b tm_loop
tm_tab:
    add x19, x19, #1
    ldr d0, [sp, #0]
    fcmp d0, #0.0
    b.eq tm_tabpx
    fdiv d0, d8, d0                  // pen/tabw (origin = substring start)
    frintm d0, d0
    fcvtzs x10, d0
    add x10, x10, #1
    scvtf d0, x10
    ldr d1, [sp, #0]
    fmul d8, d0, d1
    mov w22, wzr                     // no kern across a tab stop
    b tm_loop
tm_tabpx:
    scvtf d0, w21
    fadd d8, d8, d0
    mov w22, wzr
    b tm_loop
tm_done:
    fcvtzs x0, d8                    // floor (non-negative total)
    b tm_ret
tm_zero:
    mov x0, xzr
tm_ret:
    add sp, sp, #16
    ldp d8, d9, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_text_width_aa(x0 = cstr, w1 = size_px) -> x0 = width px (#150)
// AA-API sizing: dstcell = max(size/8,2)*8, em = dstcell*44/48.
.global fb_text_width_aa
.type fb_text_width_aa, @function
fb_text_width_aa:
    lsr w1, w1, #3
    cmp w1, #2
    b.hs 1f
    mov w1, #2
1:
    lsl w1, w1, #3
    b ttf_measure

// fb_text_width(x0 = cstr, w1 = scale) -> x0 = width px (#150)
// Classic-API sizing: dstcell = 8*scale (scale clamped >= 1).
.global fb_text_width
.type fb_text_width, @function
fb_text_width:
    cmp w1, #1
    b.hs 1f
    mov w1, #1
1:
    lsl w1, w1, #3
    b ttf_measure

// fb_line_height_aa(w0 = size_px) -> x0 = dstcell px (#150)
// One line step for AA-API text (next line y += dstcell).
.global fb_line_height_aa
.type fb_line_height_aa, @function
fb_line_height_aa:
    lsr w0, w0, #3
    cmp w0, #2
    b.hs 1f
    mov w0, #2
1:
    lsl w0, w0, #3
    ret

// fb_line_height(w0 = scale) -> x0 = dstcell px (#150)
.global fb_line_height
.type fb_line_height, @function
fb_line_height:
    cmp w0, #1
    b.hs 1f
    mov w0, #1
1:
    lsl w0, w0, #3
    ret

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
    lsl w24, w5, #3                  // dstcell = 8*scale
    mov w0, w24
    bl ttf_em_px
    mov w25, w0                      // px
    mov w1, w24
    mov x0, x20
    bl ttf_baseline
    mov x26, x0                      // baseline y
    mov w0, w21
    bl ttf_clamp_cp
    mov x0, x19
    mov x1, x26
    mov w2, w0
    mov w3, w22
    mov w4, w23
    mov w5, w25
    mov x6, xzr
    bl ttf_put_glyph
    ldp x25, x26, [sp], #16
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
    mov x6, xzr
    bl ttf_put_glyph
    cmn x0, #1
    b.eq fdt_advance_px
    adrp x9, g_ttf_advance
    add x9, x9, :lo12:g_ttf_advance
    ldr d0, [x9]
    fadd d8, d8, d0
    mov w26, w28
    b fdt_loop
fdt_advance_px:
    scvtf d0, x24
    fadd d8, d8, d0
    mov w26, wzr
    b fdt_loop
fdt_done:
    ldp d8, d9, [sp], #16
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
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
    lsl w23, w23, #3                 // dstcell
    mov w0, w23
    bl ttf_em_px
    mov w24, w0                      // px
    mov w1, w23
    mov x0, x20
    bl ttf_baseline
    mov x26, x0
    mov w0, w21
    bl ttf_clamp_cp
    mov x0, x19
    mov x1, x26
    mov w2, w0
    mov w3, w22
    mov w4, wzr
    mov w5, w24
    mov x6, xzr
    bl ttf_put_glyph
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
    mov w5, w4                       // size -> arg5
    mov w4, w3                       // fg -> arg4
    mov x3, x2                       // scan for NUL end
1:  ldrb w9, [x3]
    cbz w9, 2f
    add x3, x3, #1
    b 1b
2:  mov x6, xzr                      // no additional right clip
    b ttf_draw_text_aa_n

// ttf_draw_text_aa_n(x0 = x, x1 = y, x2 = str, x3 = end, w4 = fg,
//                    w5 = size_px, x6 = exclusive clip-right (0 = none))
// Bounded draw loop (end exclusive); used by the wrapped painter (#152).
.type ttf_draw_text_aa_n, @function
ttf_draw_text_aa_n:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    stp d8, d9, [sp, #-16]!
    sub sp, sp, #32                  // tabw, origin x, right clip
    mov x19, x2
    mov x22, x3                      // end (exclusive)
    mov w21, w4
    mov x28, x0                      // entry pen x
    mov x27, x1                      // entry y
    str x6, [sp, #16]                // optional exclusive right clip
    lsr w23, w5, #3
    cmp w23, #2
    b.hs 1f
    mov w25, #2
1:
    lsl x25, x25, #3                     // advance per char
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w25, [x9]
    mov w26, wzr
    scvtf d8, x28
    str d8, [sp, #8]                 // tab stops are relative to entry x

    // compute tabw = 8 * spacew (#155)
    adrp x9, g_ttf_upem
    add x9, x9, :lo12:g_ttf_upem
    ldr w9, [x9]
    cbz w9, 2f
    scvtf d0, w9
    scvtf d1, w24                    // em_px
    fdiv d9, d1, d0                  // sx = em_px / upem
    mov w0, #0x20
    bl fb_ttf_lookup
    cmp x0, #0
    b.lt 2f
    bl ttf_hor_metrics               // x0 = space advance units
    cmn x0, #1
    b.eq 2f
    scvtf d0, x0
    fmul d0, d0, d9                  // spacew px
    fmov d1, #8.0
    fmul d0, d0, d1                  // tabw = 8 * spacew
    str d0, [sp, #0]
    b 3f
2:
    str xzr, [sp, #0]
3:
fdaa_loop:
    cmp x19, x22                     // bounded by end (decoder consumes)
    b.hs fdaa_done
    ldrb w9, [x19]
    cmp w9, #9                       // check tab before UTF-8 clamps controls to space
    b.eq fdaa_tab
    mov x0, x19
    bl ttf_utf8_decode               // w1 = cp, x0 = next ptr (#154)
    mov x19, x0
    mov w27, w1
    mov w0, w27
    bl fb_ttf_lookup
    cmp x0, #0
    b.lt fdaa_advance_px
    mov w28, w0
    cbz w26, fdaa_nokern
    mov w0, w26
    mov w1, w28
    mov w2, w24
    bl fb_ttf_kern
    fadd d8, d8, d0
fdaa_nokern:
    fmov d0, d8
    frintm d0, d0
    fcvtzs w9, d0
    cmp w9, w25
    b.ge fdaa_done
    mov x0, x9
    mov x1, x20
    mov w2, w27
    mov w3, w21
    mov w4, wzr
    mov w5, w24
    ldr x6, [sp, #16]
    bl ttf_put_glyph
    cmn x0, #1
    b.eq fdaa_advance_px
    adrp x9, g_ttf_advance
    add x9, x9, :lo12:g_ttf_advance
    ldr d0, [x9]
    fadd d8, d8, d0
    mov w26, w28
    b fdaa_loop
fdaa_advance_px:
    scvtf d0, x24
    fadd d8, d8, d0
    mov w26, wzr
    b fdaa_loop
fdaa_tab:
    add x19, x19, #1
    ldr d0, [sp, #0]
    fcmp d0, #0.0
    b.eq fdaa_advance_px             // no tabw: single-space fallback
    ldr d1, [sp, #8]
    fsub d1, d8, d1                  // pen relative to string start
    fdiv d1, d1, d0                  // local pen / tabw
    frintm d1, d1
    fcvtzs x9, d1
    add x9, x9, #1
    scvtf d1, x9
    ldr d0, [sp, #0]
    fmul d1, d1, d0
    ldr d0, [sp, #8]
    fadd d8, d0, d1                  // pen = next tab stop from entry x
    mov w26, wzr                     // no kern across a tab stop
    b fdaa_loop
fdaa_done:
    add sp, sp, #32
    ldp d8, d9, [sp], #16
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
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

// fb_truncate(x0 = str, x1 = end, w2 = max_px, w3 = dstcell) -> x0 = clipped_str_end ptr
// Returns an end pointer such that str[:end] (exclusive) plus "..." fits within max_px.
// "..." is 3 periods (ASCII 0x2E), simple fallback when U+2026 glyph unavailable.
// Uses ttf_measure_n for bounded measurement (dstcell units, not size_px).
// If the full string already fits, returns end unchanged; if no prefix
// leaves room, returns str. The draw wrapper omits an ellipsis that cannot fit.
// Preserves x19-x28, d8/d9.
.global fb_truncate
.type fb_truncate, @function
fb_truncate:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // str ptr
    mov x20, x1                      // end (exclusive)
    mov w21, w2                      // max_px
    mov w22, w3                      // dstcell
    mov x25, x19                     // best = str (empty prefix fallback)

    // ellipsis width ("...", 3 bytes) at dstcell
    adrp x9, .LC_ellipsis3
    add x9, x9, :lo12:.LC_ellipsis3
    mov x0, x9
    add x1, x9, #3
    mov w2, w22
    bl ttf_measure_n                 // x0 = ellipsis width
    mov x23, x0                      // ellw (0 = font not loaded)

    // full width; fits -> return end untouched
    mov x0, x19
    mov x1, x20
    mov w2, w22
    bl ttf_measure_n
    cmp x0, x21
    b.ls ft_ret_end                  // full fits: return original end
    cmp x23, x21
    b.hi ft_ret_str                  // ellipsis itself cannot fit

    // available prefix budget = max_px - ellw
    sub x24, x21, x23

    // greedy scan: longest prefix (in whole codepoints) with
    // width <= avail
    mov x26, x19                     // cursor
ft_scan:
    cmp x26, x20
    b.hs ft_done
    mov x0, x19
    mov x1, x26
    mov w2, w22
    bl ttf_measure_n
    cmp x0, x24
    b.hi ft_next                     // prefix no longer fits
    mov x25, x26                     // best = cursor
ft_next:
    mov x0, x26
    bl ttf_utf8_decode               // x0 = next ptr (NUL-safe)
    cmp x0, x20
    b.hs ft_done
    mov x26, x0
    b ft_scan

ft_done:
    mov x0, x25                      // clipped end (>= str)
    b ft_ret
ft_ret_end:
    mov x0, x20
    b ft_ret
ft_ret_str:
    mov x0, x19
ft_ret:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.align 4
.LC_ellipsis3:
    .ascii "..."                      // 3 ASCII periods (UTF-8: 2E 2E 2E)

.balign 4
// fb_draw_truncated(x0 = x, x1 = y, x2 = str, w3 = fg, w4 = size_px, w5 = max_px)
// Draws the string clipped to max_px with "..." appended when
// truncated (ellipsis drawn right after the clipped prefix, not
// at the origin). Returns x0 = width drawn (prefix + ellipsis, or
// the full width when nothing was cut). Glyph pixels are clipped at
// x + max_px; if even "..." cannot fit, draws nothing. size_px is
// converted to dstcell internally for all measure calls.
// Preserves x19-x26.
.global fb_draw_truncated
.type fb_draw_truncated, @function
fb_draw_truncated:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    cbz x2, fd_ret_zero
    mov x23, x0                      // x
    mov x24, x1                      // y
    mov x19, x2                      // str
    mov w20, w3                      // fg
    mov w21, w4                      // size_px
    mov w22, w5                      // max_px
    lsr w25, w21, #3
    cmp w25, #2
    b.hs 1f
    mov w25, #2
1:
    lsl w25, w25, #3                 // dstcell

    // end = NUL scan
    mov x26, x19
fd_end_scan:
    ldrb w9, [x26]
    cbz w9, fd_end_done
    add x26, x26, #1
    b fd_end_scan
fd_end_done:

    // ellipsis width at dstcell
    adrp x9, .LC_ellipsis3
    add x9, x9, :lo12:.LC_ellipsis3
    mov x0, x9
    add x1, x9, #3
    mov w2, w25
    bl ttf_measure_n
    cbz x0, fd_full                  // no font: draw full string
    mov x27, x0                      // ellw

    // full width
    mov x0, x19
    mov x1, x26
    mov w2, w25
    bl ttf_measure_n                 // fullw
    cmp x0, x22
    b.ls fd_full                     // fits: draw everything

    // ellipsis alone exceeds max_px: no pixels can fit
    cmp x27, x22
    b.hi fd_no_draw
    b.eq fd_ell_only

    // truncate to leave room for the ellipsis
    mov x0, x19
    mov x1, x26
    mov w2, w22
    mov w3, w25
    bl fb_truncate
    mov x28, x0                      // clipped end

    // prefix width (for ellipsis x position and return value)
    mov x0, x19
    mov x1, x28
    mov w2, w25
    bl ttf_measure_n
    mov x25, x0                      // prefix width px

    // draw prefix
    mov x0, x23
    mov x1, x24
    mov x2, x19
    mov x3, x28
    mov w4, w20
    mov w5, w21
    add x6, x23, x22
    bl ttf_draw_text_aa_n

    // draw ellipsis after the prefix
    add x0, x23, x25
    mov x1, x24
    adrp x2, .LC_ellipsis3
    add x2, x2, :lo12:.LC_ellipsis3
    mov x3, x2
    add x3, x3, #3
    mov w4, w20
    mov w5, w21
    add x6, x23, x22
    bl ttf_draw_text_aa_n

    add x0, x25, x27                 // return prefix + ellw
    b fd_ret

fd_ell_only:
    adrp x2, .LC_ellipsis3
    add x2, x2, :lo12:.LC_ellipsis3
    mov x0, x23
    mov x1, x24
    mov x3, x2
    add x3, x3, #3
    mov w4, w20
    mov w5, w21
    add x6, x23, x22
    bl ttf_draw_text_aa_n
    mov x0, x27                      // return ellw
    b fd_ret

fd_no_draw:
    mov x0, xzr
    b fd_ret

fd_full:
    mov x0, x23
    mov x1, x24
    mov x2, x19
    mov x3, x26
    mov w4, w20
    mov w5, w21
    add x6, x23, x22
    bl ttf_draw_text_aa_n
    mov x0, x19
    mov x1, x26
    mov w2, w25
    bl ttf_measure_n                 // return full width
    b fd_ret

fd_ret_zero:
    mov x0, xzr
fd_ret:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
