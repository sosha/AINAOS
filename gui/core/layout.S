// Static widget-table hit testing for XML-generated āinaUI layouts.
.include "include/asm_macros.inc"

.section .text

// ainaui_layout_hit_test(x0 = widget table, w1 = count, w2 = x, w3 = y)
// -> w0 = hit id (0 when no widget hit). Widget records are 48 bytes.
FUNC_BEGIN ainaui_layout_hit_test
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov w20, w1
    mov w21, w2
    mov w22, w3
1:
    cbz w20, 3f
    ldr w4, [x19, #0]
    ldr w5, [x19, #4]
    ldr w6, [x19, #8]
    ldr w7, [x19, #12]
    cmp w21, w4
    b.lo 2f
    add w8, w4, w6
    cmp w21, w8
    b.hs 2f
    cmp w22, w5
    b.lo 2f
    add w8, w5, w7
    cmp w22, w8
    b.hs 2f
    ldr w0, [x19, #20]
    b 4f
2:
    add x19, x19, #48
    sub w20, w20, #1
    b 1b
3:
    mov w0, #0
4:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ret
FUNC_END ainaui_layout_hit_test
