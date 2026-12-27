// gui/widgets/button.S — Reusable āinaUI rounded button & hit-box helper.
// Uses include/theme.inc tokens and lib/math.S. Zero direct hal/kernel calls.

.include "include/asm_macros.inc"
.include "include/theme.inc"

// struct ainaui_btn (32 bytes, naturally aligned)
.equ BTN_OFF_X_I32,       0x00
.equ BTN_OFF_Y_I32,       0x04
.equ BTN_OFF_W_I32,       0x08
.equ BTN_OFF_H_I32,       0x0C
.equ BTN_OFF_HIT_U32,     0x10
.equ BTN_OFF_FILL_U32,    0x14
.equ BTN_OFF_LABEL_U64,   0x18
.equ BTN_SIZE,            32

.section .text

// ainaui_btn_hit_test(x0 = btn_table*, w1 = count, w2 = tap_x, w3 = tap_y) -> w0 = hit_id (0 if miss)
FUNC_BEGIN ainaui_btn_hit_test
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // table
    mov w20, w1                      // count
    mov w21, w2                      // tap_x
    mov w22, w3                      // tap_y
    mov w23, #0                      // i

1:
    cmp w23, w20
    b.hs 2f
    lsl x24, x23, #5                 // i * 32
    add x24, x19, x24                // &btn[i]
    mov w0, w21
    mov w1, w22
    ldr w2, [x24, #BTN_OFF_X_I32]
    ldr w3, [x24, #BTN_OFF_Y_I32]
    ldr w4, [x24, #BTN_OFF_W_I32]
    ldr w5, [x24, #BTN_OFF_H_I32]
    bl lib_rect_contains
    cbnz w0, 3f
    add w23, w23, #1
    b 1b
3:
    ldr w0, [x24, #BTN_OFF_HIT_U32]
    b 4f
2:
    mov w0, #0
4:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_btn_hit_test
