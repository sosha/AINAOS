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
