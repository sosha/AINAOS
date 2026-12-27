// lib/math.S — Pure integer/geometry helpers for āinaUI and kernel.

.include "include/asm_macros.inc"

.section .text

// lib_clamp_i64(x0 = val, x1 = lo, x2 = hi) -> x0
FUNC_BEGIN lib_clamp_i64
    cmp x0, x1
    csel x0, x1, x0, lt
    cmp x0, x2
    csel x0, x2, x0, gt
    ret
FUNC_END lib_clamp_i64

// lib_rect_contains(w0 = px, w1 = py, w2 = rx, w3 = ry, w4 = rw, w5 = rh) -> w0 = 1/0
FUNC_BEGIN lib_rect_contains
    cmp w0, w2
    b.lt 1f
    add w6, w2, w4
    cmp w0, w6
    b.ge 1f
    cmp w1, w3
    b.lt 1f
    add w7, w3, w5
    cmp w1, w7
    b.ge 1f
    mov w0, #1
    ret
1:
    mov w0, #0
    ret
FUNC_END lib_rect_contains

// lib_align_up(x0 = val, x1 = align_pow2) -> x0
FUNC_BEGIN lib_align_up
    sub x2, x1, #1
    add x0, x0, x2
    bic x0, x0, x2
    ret
FUNC_END lib_align_up
