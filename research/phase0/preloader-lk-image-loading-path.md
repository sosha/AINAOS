// gui/bridge/fb_hw_bridge.S — Framebuffer hardware bridge (Phase 2, ex drivers/fb_lk.S).
//
// Generic bridge half of the old fb_lk driver: owns the g_fb_* geometry
// globals, fb_set_mode/fb_info (the QEMU fake-FB path), pixel/rect/clear
// primitives and fb_flush (D-cache clean; on MT6795 it then calls the
// platform fb_hw_trigger pulse in platform/mt6795/fb_lk_reuse.S).
// GUI logic must go through the gui_fb_* wrappers at the bottom of this
// file, never through MMIO. This file contains no panel/DSI init.

.section .bss
.balign 8
.global g_fb_base
g_fb_base:
    .zero 8
.global g_fb_width
g_fb_width:
    .zero 4
.global g_fb_height
g_fb_height:
    .zero 4
.global g_fb_stride
g_fb_stride:
    .zero 4
.global g_fb_ovl_en
g_fb_ovl_en:
    .zero 4
.global g_fb_ovl_size
g_fb_ovl_size:
    .zero 4
.global g_fb_ovl_pitch
g_fb_ovl_pitch:
    .zero 4
.global g_fb_dtb_fb
g_fb_dtb_fb:
    .zero 8
.global g_fb_source
g_fb_source:
    .zero 4                         // 0 = none, 1 = OVL0, 2 = DTB

.section .text
.align 4

// fb_is_valid_ram(x0 = addr) -> w0 = 1 if within MT6795 3 GiB DRAM (0x40000000..0xFFFFFFFF), 0 otherwise.
// NOTE: LK reserves fb_base via mblock_reserve near the top of DRAM (0xEC000000..0xFFFFFFFF),
// outside Linux System RAM ranges in /proc/iomem.
.global fb_is_valid_ram
.type fb_is_valid_ram, @function
fb_is_valid_ram:
    tst x0, #3                       // must be 32-bit pixel aligned
    b.ne 1f
    movz x9, #0x4000, lsl #16        // 0x40000000 (start of DRAM)
    cmp x0, x9
    b.lo 1f
    movz x9, #0x0001, lsl #32        // 0x100000000 (4 GiB ceiling = end of 3 GiB DRAM)
    cmp x0, x9
    b.hs 1f
    mov w0, #1
    ret
1:
    mov w0, #0
    ret

// fb_set_mode(x0 = base, x1 = width, x2 = height, x3 = stride)
// Override active framebuffer geometry (used by probe and QEMU unit tests).
.global fb_set_mode
.type fb_set_mode, @function
fb_set_mode:
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    str x0, [x9]
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    str w1, [x9]
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    str w2, [x9]
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    str w3, [x9]
    ret

// fb_info(x0 = out_struct_or_0) -> x0 = base, x1 = width, x2 = height, x3 = stride
// If x0 != 0 writes { u64 base, u32 width, u32 height, u32 stride, u32 fmt(1=RGBA8888) }.
.global fb_info
.type fb_info, @function
fb_info:
    mov x9, x0
    adrp x10, g_fb_base
    add x10, x10, :lo12:g_fb_base
    ldr x0, [x10]
    adrp x10, g_fb_width
    add x10, x10, :lo12:g_fb_width
    ldr w1, [x10]
    adrp x10, g_fb_height
    add x10, x10, :lo12:g_fb_height
    ldr w2, [x10]
    adrp x10, g_fb_stride
    add x10, x10, :lo12:g_fb_stride
    ldr w3, [x10]
    cbz x9, 1f
    str x0, [x9, #0]
    str w1, [x9, #8]
    str w2, [x9, #12]
    str w3, [x9, #16]
    mov w10, #1                      // fmt = 1 (RGBA8888 little-endian)
    str w10, [x9, #20]
1:
    ret

// fb_pixel(x0 = x, x1 = y, w2 = rgba) — clipped 32-bpp pixel write
.global fb_pixel
.type fb_pixel, @function
fb_pixel:
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x10, [x9]
    cbz x10, 1f
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w11, [x9]
    cmp x0, x11
    b.hs 1f
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w12, [x9]
    cmp x1, x12
    b.hs 1f
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w13, [x9]
    mul x11, x1, x13
    add x10, x10, x11
    str w2, [x10, x0, lsl #2]
1:
    ret

// fb_rect(x0 = x, x1 = y, x2 = w, x3 = h, w4 = rgba) — clipped solid rectangle
.global fb_rect
.type fb_rect, @function
fb_rect:
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x10, [x9]                    // x10 = fb_base
    cbz x10, rect_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w11, [x9]                    // x11 = fb_width
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w12, [x9]                    // x12 = fb_height
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w13, [x9]                    // x13 = stride

    // Clamp against screen bounds (unsigned bounds: offscreen if x >= fb_width or y >= fb_height)
    cmp x0, x11
    b.hs rect_done
    cmp x1, x12
    b.hs rect_done
    cbz x2, rect_done
    cbz x3, rect_done

    sub x14, x11, x0                 // max_w = fb_width - x
    cmp x2, x14
    csel x2, x2, x14, lo
    sub x14, x12, x1                 // max_h = fb_height - y
    cmp x3, x14
    csel x3, x3, x14, lo

    mul x14, x1, x13
    add x10, x10, x14
    add x10, x10, x0, lsl #2         // x10 = top-left pixel ptr

    // #160: fill 16 px/iter (4x stp pairs of the duplicated colour,
    // 4px per stp) + 4px pair loop + scalar tail; was 1 px/iter.
    mov w16, w4
    orr x16, x16, x16, lsl #32       // x16 = {color, color} (2 px per store)
rect_row:
    mov x15, xzr                     // col
    mov x9, x10                      // row cursor
rect_quad:                           // 16 px/iter (4x stp of 4px each)
    sub x14, x2, x15                 // remaining px in row
    cmp x14, #16
    b.lo rect_pair
    stp x16, x16, [x9], #16
    stp x16, x16, [x9], #16
    stp x16, x16, [x9], #16
    stp x16, x16, [x9], #16
    add x15, x15, #16
    b rect_quad
rect_pair:                           // 4 px/iter
    sub x14, x2, x15
    cmp x14, #4
    b.lo rect_tail
    stp x16, x16, [x9], #16
    add x15, x15, #4
    b rect_pair
rect_tail:                           // 0..3 px scalar tail (x14 = remaining)
    cbz x14, rect_next_row
    str w4, [x9], #4
    sub x14, x14, #1
    b rect_tail
rect_next_row:
    add x10, x10, x13
    subs x3, x3, #1
    b.ne rect_row
rect_done:
    ret

// fb_clear(w0 = rgba) — fill the active framebuffer with solid color
.global fb_clear
.type fb_clear, @function
fb_clear:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w4, w0
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w2, [x9]
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w3, [x9]
    mov x0, #0
    mov x1, #0
    bl fb_rect
    ldp x29, x30, [sp], #16
    ret

// fb_rect_outline(x0 = x, x1 = y, x2 = w, x3 = h, w4 = thick, w5 = rgba)
.global fb_rect_outline
.type fb_rect_outline, @function
fb_rect_outline:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                      // x
    mov x20, x1                      // y
    mov x21, x2                      // w
    mov x22, x3                      // h
    mov w23, w4                      // thick
    mov w24, w5                      // color
    cbz w23, 1f
    // Top bar: (x, y, w, thick)
    mov x3, x23
    mov w4, w24
    bl fb_rect
    // Bottom bar: (x, y + h - thick, w, thick)
    mov x0, x19
    add x1, x20, x22
    sub x1, x1, x23
    mov x2, x21
    mov x3, x23
    mov w4, w24
    bl fb_rect
    // Left bar: (x, y, thick, h)
    mov x0, x19
    mov x1, x20
    mov x2, x23
    mov x3, x22
    mov w4, w24
    bl fb_rect
    // Right bar: (x + w - thick, y, thick, h)
    add x0, x19, x21
    sub x0, x0, x23
    mov x1, x20
    mov x2, x23
    mov x3, x22
    mov w4, w24
    bl fb_rect
1:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_blend(w0 = dst_rgba, w1 = src_rgba, w2 = alpha 0..255) -> w0 = result
// Per-channel: out = dst*(1-a) + src*a (a = alpha/255), alpha forced 0xFF.
// Fast /255: out = (v*257 + 32768) >> 16 where v <= 255*255 (error < 1).
.global fb_blend
.type fb_blend, @function
fb_blend:
    cmp w2, #255
    b.ls 1f
    mov w2, #255
1:
    mov w15, #255
    sub w15, w15, w2                 // w15 = 255 - alpha
    // R channel -> w16
    lsr w12, w0, #16
    and w12, w12, #255
    lsr w13, w1, #16
    and w13, w13, #255
    mul w14, w12, w15
    madd w12, w13, w2, w14
    mov w14, #257
    mul w12, w12, w14
    mov w14, #32768
    add w12, w12, w14
    lsr w16, w12, #16
    and w16, w16, #255
    // G channel -> w17
    lsr w12, w0, #8
    and w12, w12, #255
    lsr w13, w1, #8
    and w13, w13, #255
    mul w14, w12, w15
    madd w12, w13, w2, w14
    mov w14, #257
    mul w12, w12, w14
    mov w14, #32768
    add w12, w12, w14
    lsr w17, w12, #16
    and w17, w17, #255
    // B channel -> w18
    and w12, w0, #255
    and w13, w1, #255
    mul w14, w12, w15
    madd w12, w13, w2, w14
    mov w14, #257
    mul w12, w12, w14
    mov w14, #32768
    add w12, w12, w14
    lsr w18, w12, #16
    and w18, w18, #255
    movz w0, #0xFF00, lsl #16
    orr w0, w0, w16, lsl #16
    orr w0, w0, w17, lsl #8
    orr w0, w0, w18
    ret

// fb_blend_fill(x0 = x, x1 = y, x2 = w, x3 = h, w4 = src_rgba, w5 = alpha)
// Alpha-blends a solid source colour over a clipped rectangle of g_fb_base.
.global fb_blend_fill
.type fb_blend_fill, @function
fb_blend_fill:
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
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x25, [x9]
    cbz x25, bf_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w9, [x9]
    cmp x19, x9
    b.hs bf_done
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w9, [x9]
    cmp x20, x9
    b.hs bf_done
    cbz x21, bf_done
    cbz x22, bf_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w9, [x9]
    sub x10, x9, x19
    cmp x21, x10
    csel x21, x21, x10, lo
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w9, [x9]
    sub x10, x9, x20
    cmp x22, x10
    csel x22, x22, x10, lo
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w26, [x9]                    // 32-bit global! x-load would merge g_fb_ovl_en (next word) into stride high half -> ~4 GiB stride on HW (ovl_en=1), abort on row 1. QEMU ovl_en=0 masked it.
    mul x10, x20, x26
    add x25, x25, x10
    add x25, x25, x19, lsl #2        // x25 = top-left pixel ptr
bf_row:
    mov x9, #0
bf_col:
    cmp x9, x21
    b.hs bf_next_row
    ldr w0, [x25, x9, lsl #2]
    mov w1, w23
    mov w2, w24
    bl fb_blend
    str w0, [x25, x9, lsl #2]
    add x9, x9, #1
    b bf_col
bf_next_row:
    add x25, x25, x26
    subs x22, x22, #1
    b.ne bf_row
bf_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// grad_row_color(w0 = i, w1 = h, w2 = top, w3 = bottom) -> w0 = row colour
// Leaf helper: per-channel linear interpolation, clamped 0..255.
grad_row_color:
    cmp w1, #2
    b.hs 1f
    mov w0, w2
    ret
1:
    sub w9, w1, #1                   // denom = h-1
    // R -> w16
    lsr w12, w2, #16
    and w12, w12, #255
    lsr w13, w3, #16
    and w13, w13, #255
    sub w14, w13, w12
    mul w14, w14, w0
    sdiv w14, w14, w9
    add w16, w12, w14
    cmp w16, #0
    b.ge 2f
    mov w16, #0
2:
    cmp w16, #255
    b.le 3f
    mov w16, #255
3:
    // G -> w17
    lsr w12, w2, #8
    and w12, w12, #255
    lsr w13, w3, #8
    and w13, w13, #255
    sub w14, w13, w12
    mul w14, w14, w0
    sdiv w14, w14, w9
    add w17, w12, w14
    cmp w17, #0
    b.ge 4f
    mov w17, #0
4:
    cmp w17, #255
    b.le 5f
    mov w17, #255
5:
    // B -> w18
    and w12, w2, #255
    and w13, w3, #255
    sub w14, w13, w12
    mul w14, w14, w0
    sdiv w14, w14, w9
    add w18, w12, w14
    cmp w18, #0
    b.ge 6f
    mov w18, #0
6:
    cmp w18, #255
    b.le 7f
    mov w18, #255
7:
    movz w0, #0xFF00, lsl #16
    orr w0, w0, w16, lsl #16
    orr w0, w0, w17, lsl #8
    orr w0, w0, w18
    ret

// rr_inset(x0 = row_i, x1 = h, x2 = radius) -> x0 = corner inset for this row
// inset = radius - floor(sqrt(radius^2 - dy^2)) on corner rows, else 0.
rr_inset:
    cbz x2, 9f
    cmp x0, x2
    b.hs 1f
    sub x3, x2, #1
    sub x3, x3, x0                   // top rows: dy = r-1-i
    b 3f
1:
    sub x3, x1, x2                   // bottom start = h-r
    cmp x0, x3
    b.lo 9f
    sub x3, x0, x3                   // bottom rows: dy = i-(h-r)
3:
    mul x4, x2, x2
    mul x5, x3, x3
    sub x4, x4, x5                   // val = r^2 - dy^2
    mov x9, #0                       // s = isqrt(val)
4:
    add x10, x9, #1
    mul x11, x10, x10
    cmp x11, x4
    b.hi 5f
    mov x9, x10
    b 4b
5:
    sub x0, x2, x9
    ret
9:
    mov x0, #0
    ret

// fb_draw_gradient(x0 = x, x1 = y, x2 = w, x3 = h, w4 = top, w5 = bottom)
// Vertical linear gradient, clipped to screen (row segments via fb_rect).
.global fb_draw_gradient
.type fb_draw_gradient, @function
fb_draw_gradient:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, xzr, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov w23, w4
    mov w24, w5
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w9, [x9]
    cmp x19, x9
    b.hs gr_done
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w9, [x9]
    cmp x20, x9
    b.hs gr_done
    cbz x21, gr_done
    cbz x22, gr_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w9, [x9]
    sub x10, x9, x19
    cmp x21, x10
    csel x21, x21, x10, lo
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w9, [x9]
    sub x10, x9, x20
    cmp x22, x10
    csel x22, x22, x10, lo
    mov x25, #0                      // i
gr_row:
    cmp x25, x22
    b.hs gr_done
    mov w0, w25
    mov w1, w22
    mov w2, w23
    mov w3, w24
    bl grad_row_color
    mov w4, w0
    mov x0, x19
    add x1, x20, x25
    mov x2, x21
    mov x3, #1
    bl fb_rect
    add x25, x25, #1
    b gr_row
gr_done:
    ldp x25, xzr, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_draw_rounded_rect(x0 = x, x1 = y, x2 = w, x3 = h, x4 = radius, w5 = color)
// radius == 0 degrades to fb_rect. Clipped to screen bounds.
.global fb_draw_rounded_rect
.type fb_draw_rounded_rect, @function
fb_draw_rounded_rect:
    cbnz x4, 1f
    mov w4, w5
    b fb_rect
1:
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
    mov x23, x4
    mov w24, w5
    cmp x21, x22
    csel x9, x21, x22, lo
    lsr x9, x9, #1
    cmp x23, x9
    csel x23, x23, x9, lo
    cbz x23, 2f
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w9, [x9]
    cmp x19, x9
    b.hs rr_done
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w9, [x9]
    cmp x20, x9
    b.hs rr_done
    cbz x21, rr_done
    cbz x22, rr_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w9, [x9]
    sub x10, x9, x19
    cmp x21, x10
    csel x21, x21, x10, lo
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w9, [x9]
    sub x10, x9, x20
    cmp x22, x10
    csel x22, x22, x10, lo
    mov x25, #0                      // i
rr_row:
    cmp x25, x22
    b.hs rr_done
    mov x0, x25
    mov x1, x22
    mov x2, x23
    bl rr_inset
    mov x26, x0                      // inset
    add x0, x19, x26
    add x1, x20, x25
    mov x2, x21
    sub x2, x2, x26, lsl #1
    cmp x2, #0
    b.le rr_next
    mov x3, #1
    mov w4, w24
    bl fb_rect
rr_next:
    add x25, x25, #1
    b rr_row
2:
    mov w4, w24                      // clamped radius 0: plain rect
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl fb_rect
rr_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_draw_gradient_rounded(x0 = x, x1 = y, x2 = w, x3 = h, x4 = radius,
//                          w5 = top, w6 = bottom)
// Gradient fill with rounded corners (HOME tiles, Part B composition).
.global fb_draw_gradient_rounded
.type fb_draw_gradient_rounded, @function
fb_draw_gradient_rounded:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    mov w24, w5
    mov w27, w6
    cmp x21, x22
    csel x9, x21, x22, lo
    lsr x9, x9, #1
    cmp x23, x9
    csel x23, x23, x9, lo
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w9, [x9]
    cmp x19, x9
    b.hs rrgr_done
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w9, [x9]
    cmp x20, x9
    b.hs rrgr_done
    cbz x21, rrgr_done
    cbz x22, rrgr_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w9, [x9]
    sub x10, x9, x19
    cmp x21, x10
    csel x21, x21, x10, lo
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w9, [x9]
    sub x10, x9, x20
    cmp x22, x10
    csel x22, x22, x10, lo
    mov x25, #0                      // i
rrgr_row:
    cmp x25, x22
    b.hs rrgr_done
    mov w0, w25
    mov w1, w22
    mov w2, w24
    mov w3, w27
    bl grad_row_color
    mov w28, w0
    mov x0, x25
    mov x1, x22
    mov x2, x23
    bl rr_inset
    mov x26, x0
    add x0, x19, x26
    add x1, x20, x25
    mov x2, x21
    sub x2, x2, x26, lsl #1
    cmp x2, #0
    b.le rrgr_next
    mov x3, #1
    mov w4, w28
    bl fb_rect
rrgr_next:
    add x25, x25, #1
    b rrgr_row
rrgr_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_flush() — clean D-cache to PoC across framebuffer and trigger MT6795 DSI0 scanout.
.global fb_flush
.type fb_flush, @function
fb_flush:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x10, [x9]
    cbz x10, 9f
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w11, [x9]
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w12, [x9]
    mul x11, x11, x12
    add x11, x10, x11
    bic x10, x10, #63
1:
    cmp x10, x11
    b.hs 2f
    dc cvac, x10
    add x10, x10, #64
    b 1b
2:
    dsb sy
#ifdef PLATFORM_MT6795
    bl fb_hw_trigger
#endif
9:
    ldp x29, x30, [sp], #16
    ret

// ---- GUI HAL wrappers (the only framebuffer entry points for gui/logic) ----
// gui_fb_init(x0 = out_struct_or_0) -> x0 = base, x1 = width, x2 = height, x3 = stride
.global gui_fb_init
.type gui_fb_init, @function
gui_fb_init:
    b fb_info

// gui_fb_set_base(x0 = base) — set the active g_fb_base (backbuffer swap in logic).
.global gui_fb_set_base
.type gui_fb_set_base, @function
gui_fb_set_base:
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    str x0, [x9]
    ret

.global gui_fb_flush
.type gui_fb_flush, @function
gui_fb_flush:
    b fb_flush

.global gui_fb_draw_rect
.type gui_fb_draw_rect, @function
gui_fb_draw_rect:
    b fb_rect

.global gui_fb_draw_rect_outline
.type gui_fb_draw_rect_outline, @function
gui_fb_draw_rect_outline:
    b fb_rect_outline

.global gui_fb_clear
.type gui_fb_clear, @function
gui_fb_clear:
    b fb_clear

.global gui_fb_draw_text
.type gui_fb_draw_text, @function
gui_fb_draw_text:
    b fb_draw_text

.global gui_fb_draw_char
.type gui_fb_draw_char, @function
gui_fb_draw_char:
    b fb_draw_char

.global gui_fb_draw_hex
.type gui_fb_draw_hex, @function
gui_fb_draw_hex:
    b fb_draw_hex

.global gui_fb_draw_dec
.type gui_fb_draw_dec, @function
gui_fb_draw_dec:
    b fb_draw_dec

.global gui_fb_draw_rounded_rect
.type gui_fb_draw_rounded_rect, @function
gui_fb_draw_rounded_rect:
    b fb_draw_rounded_rect

.global gui_fb_draw_gradient
.type gui_fb_draw_gradient, @function
gui_fb_draw_gradient:
    b fb_draw_gradient

.global gui_fb_draw_gradient_rounded
.type gui_fb_draw_gradient_rounded, @function
gui_fb_draw_gradient_rounded:
    b fb_draw_gradient_rounded

.global gui_fb_blend
.type gui_fb_blend, @function
gui_fb_blend:
    b fb_blend

.global gui_fb_blend_fill
.type gui_fb_blend_fill, @function
gui_fb_blend_fill:
    b fb_blend_fill

.global gui_fb_draw_text_aa
.type gui_fb_draw_text_aa, @function
gui_fb_draw_text_aa:
    b fb_draw_text_aa
                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  