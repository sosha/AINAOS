// gui/widgets/card.S — Reusable āinaUI card surface widget over gui/core/fb_draw.S.
// Uses include/theme.inc tokens. Zero direct hal/kernel calls.

.include "include/asm_macros.inc"
.include "include/theme.inc"

.section .text

// ainaui_card_draw(x0 = fb_info*, w1 = x, w2 = y, w3 = w, w4 = h, w5 = bg_col, w6 = accent_col_or_0)
// Draws a crisp flat card surface with optional 4px top accent stripe.
FUNC_BEGIN ainaui_card_draw
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                      // fb_info
    mov w20, w1                      // x
    mov w21, w2                      // y
    mov w22, w3                      // w
    mov w23, w4                      // h
    mov w24, w6                      // accent

    bl ainaui_fb_fill_rect

    cbz w24, 1f
    cmp w23, #4
    b.lt 1f
    mov x0, x19
    mov w1, w20
    mov w2, w21
    mov w3, w22
    mov w4, #4
    mov w5, w24
    bl ainaui_fb_fill_rect
1:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_card_draw
