// gui/core/fb_draw.S — Portable āinaUI framebuffer drawing primitives.
// Operates strictly on include/fb_abi.inc struct fb_info (zero MMIO / zero hal).

.include "include/asm_macros.inc"
.include "include/fb_abi.inc"

.section .text

// ainaui_fb_fill_rect(x0 = fb_info*, w1 = x, w2 = y, w3 = w, w4 = h, w5 = argb)
// Bounds-clipped solid RGBA8888 fill.
FUNC_BEGIN ainaui_fb_fill_rect
    ldr x6, [x0, #FB_OFF_ADDR_U64]
    cbz x6, fr_done
    ldr w7, [x0, #FB_OFF_WIDTH_U32]
    ldr w8, [x0, #FB_OFF_HEIGHT_U32]
    ldr w9, [x0, #FB_OFF_STRIDE_U32]

    // Clip left/top (< 0)
    cmp w1, #0
    b.ge 1f
    add w3, w3, w1
    mov w1, #0
1:
    cmp w2, #0
    b.ge 2f
    add w4, w4, w2
    mov w2, #0
2:
    cmp w3, #0
    b.le fr_done
    cmp w4, #0
    b.le fr_done
    cmp w1, w7
    b.ge fr_done
    cmp w2, w8
    b.ge fr_done

    // Clip right/bottom
    add w10, w1, w3
    cmp w10, w7
    b.le 3f
    sub w3, w7, w1
3:
    add w10, w2, w4
    cmp w10, w8
    b.le 4f
    sub w4, w8, w2
4:
    // row_ptr = base + y*stride + x*4
    umull x11, w2, w9
    add x11, x6, x11
    add x11, x11, x1, uxtw #2
    mov w12, w4                      // rows remaining
fr_row:
    cbz w12, fr_done
    mov x13, x11
    mov w14, w3
fr_col:
    cbz w14, fr_next
    str w5, [x13], #4
    sub w14, w14, #1
    b fr_col
fr_next:
    add x11, x11, x9
    sub w12, w12, #1
    b fr_row
fr_done:
    ret
FUNC_END ainaui_fb_fill_rect

// ainaui_fb_blit_dirty(x0 = dst_fb_info*, x1 = src_fb_info*, x2 = dirty_rect*) -> x0 = bytes_copied
// Copies only the dirty { u32 x, u32 y, u32 w, u32 h } span from src to dst.
// Safe for SCTLR_EL1.A (4-byte aligned pixel copies) and clipped to dst/src bounds.
FUNC_BEGIN ainaui_fb_blit_dirty
    cbz x0, bd_zero
    cbz x1, bd_zero
    cbz x2, bd_zero

    ldr x3, [x0, #FB_OFF_ADDR_U64]   // dst_base
    ldr x4, [x1, #FB_OFF_ADDR_U64]   // src_base
    cbz x3, bd_zero
    cbz x4, bd_zero

    ldr w5, [x0, #FB_OFF_WIDTH_U32]  // max_w = min(dst_w, src_w)
    ldr w6, [x1, #FB_OFF_WIDTH_U32]
    cmp w6, w5
    csel w5, w6, w5, lo

    ldr w6, [x0, #FB_OFF_HEIGHT_U32] // max_h = min(dst_h, src_h)
    ldr w7, [x1, #FB_OFF_HEIGHT_U32]
    cmp w7, w6
    csel w6, w7, w6, lo

    ldr w7, [x0, #FB_OFF_STRIDE_U32] // dst_stride
    ldr w8, [x1, #FB_OFF_STRIDE_U32] // src_stride

    ldr w9,  [x2, #0]                // x
    ldr w10, [x2, #4]                // y
    ldr w11, [x2, #8]                // w
    ldr w12, [x2, #12]               // h

    cbz w11, bd_zero
    cbz w12, bd_zero
    cmp w9, w5
    b.hs bd_zero
    cmp w10, w6
    b.hs bd_zero

    // Clip w, h to max_w, max_h
    sub w13, w5, w9
    cmp w11, w13
    csel w11, w11, w13, lo
    sub w13, w6, w10
    cmp w12, w13
    csel w12, w12, w13, lo

    // Start pointers
    umull x13, w10, w7
    add x3, x3, x13
    add x3, x3, x9, uxtw #2          // dst_row
    umull x13, w10, w8
    add x4, x4, x13
    add x4, x4, x9, uxtw #2          // src_row

    mov x0, #0                       // bytes_copied
bd_row:
    cbz w12, bd_done
    mov x13, x3
    mov x14, x4
    mov w15, w11
bd_col:
    cbz w15, bd_next
    ldr w16, [x14], #4
    str w16, [x13], #4
    add x0, x0, #4
    sub w15, w15, #1
    b bd_col
bd_next:
    add x3, x3, x7
    add x4, x4, x8
    sub w12, w12, #1
    b bd_row
bd_zero:
    mov x0, #0
bd_done:
    ret
FUNC_END ainaui_fb_blit_dirty
