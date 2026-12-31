// gui/widgets/build_stamp.S — Corner build-stamp badge helper for āinaUI (#357).
// Computes bottom-right corner position and supplies the active runtime stamp
// string from kernel/diag.S ("beta-<sha> <platform> demo|diag").

.include "include/asm_macros.inc"

.equ STAMP_MARGIN_PX,   24
.equ STAMP_CHAR_W_PX,   18
.equ STAMP_BADGE_H_PX,  36

.section .text

// ainaui_stamp_layout(w0 = screen_w, w1 = screen_h, x2 = out_x_u32, x3 = out_y_u32) -> x0 = stamp_cstr
FUNC_BEGIN ainaui_stamp_layout
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov w19, w0                      // screen_w
    mov w20, w1                      // screen_h
    mov x21, x2                      // out_x
    mov x22, x3                      // out_y

    bl diag_stamp_str
    mov x23, x0                      // stamp_cstr
    bl lib_str_len
    mov x24, x0                      // char count

    // est_w = len * STAMP_CHAR_W_PX; x = max(0, screen_w - est_w - margin)
    mov w9, #STAMP_CHAR_W_PX
    mul w10, w24, w9
    add w10, w10, #STAMP_MARGIN_PX
    cmp w19, w10
    csel w11, w19, w10, hs
    sub w11, w11, w10
    cbz x21, 1f
    str w11, [x21]
1:
    // y = max(0, screen_h - badge_h - margin)
    mov w12, #(STAMP_BADGE_H_PX + STAMP_MARGIN_PX)
    cmp w20, w12
    csel w13, w20, w12, hs
    sub w13, w13, w12
    cbz x22, 2f
    str w13, [x22]
2:
    mov x0, x23
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_stamp_layout
