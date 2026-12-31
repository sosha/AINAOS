// gui/widgets/label.S — Reusable āinaUI bounded text & centering helpers.
// Pure logic (zero hal/kernel calls).

.include "include/asm_macros.inc"

.section .text

// ainaui_label_center_x(w0 = box_x, w1 = box_w, w2 = text_w) -> w0 = draw_x
FUNC_BEGIN ainaui_label_center_x
    cmp w2, w1
    b.hs 1f
    sub w3, w1, w2
    lsr w3, w3, #1
    add w0, w0, w3
    ret
1:
    ret
FUNC_END ainaui_label_center_x

// ainaui_label_truncate_ascii(x0 = src, x1 = dst, w2 = max_chars, w3 = dst_cap) -> w0 = out_len
// Copies up to max_chars; if truncated and max_chars >= 3, emits "..." suffix.
// Always NUL-terminates when dst_cap > 0.
FUNC_BEGIN ainaui_label_truncate_ascii
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                      // src
    mov x20, x1                      // dst
    mov w21, w2                      // max_chars
    mov w22, w3                      // dst_cap

    cbz w22, lt_zero
    // limit = min(max_chars, dst_cap - 1)
    sub w4, w22, #1
    cmp w21, w4
    csel w21, w4, w21, hi

    mov x0, x19
    bl lib_str_len                   // x0 = src_len
    cmp x0, x21
    b.ls lt_copy_all

    cmp w21, #3
    b.lo lt_copy_raw
    sub w5, w21, #3                  // prefix len
    mov x6, #0
1:
    cmp w6, w5
    b.hs 2f
    ldrb w7, [x19, x6]
    strb w7, [x20, x6]
    add w6, w6, #1
    b 1b
2:
    mov w7, #'.'
    strb w7, [x20, x6]
    add w6, w6, #1
    strb w7, [x20, x6]
    add w6, w6, #1
    strb w7, [x20, x6]
    add w6, w6, #1
    strb wzr, [x20, x6]
    mov w0, w6
    b lt_ret

lt_copy_raw:
    mov w5, w21
    mov x6, #0
3:
    cmp w6, w5
    b.hs 4f
    ldrb w7, [x19, x6]
    strb w7, [x20, x6]
    add w6, w6, #1
    b 3b
4:
    strb wzr, [x20, x6]
    mov w0, w6
    b lt_ret

lt_copy_all:
    mov x0, x20
    mov x1, x19
    mov w2, w22
    bl lib_str_copy
    b lt_ret

lt_zero:
    mov w0, #0
lt_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_label_truncate_ascii
