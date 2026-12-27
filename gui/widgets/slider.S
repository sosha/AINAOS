// gui/widgets/slider.S — Reusable horizontal slider value helper for āinaUI.
// Pure math (zero hal/kernel calls). Used by Settings brightness & volume rails.

.include "include/asm_macros.inc"

.section .text

// ainaui_slider_value_from_x(w0 = tap_x, w1 = rail_x, w2 = rail_w, w3 = max_val) -> w0
// Clamps tap_x to [rail_x, rail_x + rail_w] and returns integer in [0, max_val].
FUNC_BEGIN ainaui_slider_value_from_x
    cbz w2, 3f
    cmp w0, w1
    b.le 1f
    add w4, w1, w2
    cmp w0, w4
    b.ge 2f
    sub w5, w0, w1                   // dx
    umull x6, w5, w3                 // dx * max_val
    udiv w0, w6, w2                  // / rail_w
    ret
1:  mov w0, #0
    ret
2:  mov w0, w3
    ret
3:  mov w0, #0
    ret
FUNC_END ainaui_slider_value_from_x
