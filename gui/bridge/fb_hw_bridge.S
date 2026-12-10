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
    lsl x14, x2, #2                  // row byte span (not used if walking x15)

rect_row:
    mov x15, #0
rect_col:
    cmp x15, x2
    b.hs rect_next_row
    str w4, [x10, x15, lsl #2]
    add x15, x15, #1
    b rect_col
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
