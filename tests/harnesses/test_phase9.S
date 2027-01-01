// tests/harnesses/test_phase9.S — Tests keyboard widget, slider widget,
// clipped fb_draw rectangle fill, and mtk_uart ops binding.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/fb_abi.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
fb_mem:
    .zero (16 * 16 * 4)              // 16x16 RGBA8888 fake FB
fb_info_s:
    .zero FB_INFO_SIZE

.section .rodata
.balign 4
msg_pass: .asciz "PHASE9_TEST: PASS\r\n"
msg_fail: .asciz "PHASE9_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. keyboard hit-tests
    mov w0, #50                      // row0 col0 -> 'q'
    mov w1, #1350
    mov w2, #0
    bl ainaui_kb_hit_test
    mov w21, #1
    cmp w0, #'q'
    b.ne fail

    mov w0, #1300                    // row0 col9 -> 'p' (26 + 9*140 = 1286..1414)
    mov w1, #1350
    mov w2, #0
    bl ainaui_kb_hit_test
    mov w21, #2
    cmp w0, #'p'
    b.ne fail

    mov w0, #1200                    // DEL
    mov w1, #1820
    mov w2, #0
    bl ainaui_kb_hit_test
    mov w21, #3
    cmp w0, #200
    b.ne fail

    mov w0, #500                     // SPACE
    mov w1, #2060
    mov w2, #0
    bl ainaui_kb_hit_test
    mov w21, #4
    cmp w0, #32
    b.ne fail

    mov w0, #1100                    // ASK
    mov w1, #2060
    mov w2, #0
    bl ainaui_kb_hit_test
    mov w21, #5
    cmp w0, #202
    b.ne fail

    mov w0, #850                     // CLEAR
    mov w1, #2060
    mov w2, #0
    bl ainaui_kb_hit_test
    mov w21, #6
    cmp w0, #201
    b.ne fail

    mov w0, #50                      // SHIFT layout -> 'Q'
    mov w1, #1350
    mov w2, #1
    bl ainaui_kb_hit_test
    mov w21, #7
    cmp w0, #'Q'
    b.ne fail

    mov w0, #50                      // SYMBOLS layout -> '1'
    mov w1, #1350
    mov w2, #2
    bl ainaui_kb_hit_test
    mov w21, #8
    cmp w0, #'1'
    b.ne fail

    mov w0, #1300                    // NUMBERS layout last key -> '0'
    mov w1, #1350
    mov w2, #3
    bl ainaui_kb_hit_test
    mov w21, #9
    cmp w0, #'0'
    b.ne fail

    mov w0, #80                      // shift and layout controls
    mov w1, #1820
    mov w2, #0
    bl ainaui_kb_hit_test
    mov w21, #10
    cmp w0, #204
    b.ne fail
    mov w0, #80
    mov w1, #2060
    mov w2, #0
    bl ainaui_kb_hit_test
    mov w21, #11
    cmp w0, #205
    b.ne fail

    // 2. slider value mapping & clamping
    mov w0, #150                     // midpoint of [100, 200] -> 127/128
    mov w1, #100
    mov w2, #100
    mov w3, #255
    bl ainaui_slider_value_from_x
    mov w21, #7
    cmp w0, #127
    b.ne fail

    mov w0, #50                      // below rail -> 0
    mov w1, #100
    mov w2, #100
    mov w3, #255
    bl ainaui_slider_value_from_x
    cbnz w0, fail

    mov w0, #500                     // above rail -> 255
    mov w1, #100
    mov w2, #100
    mov w3, #255
    bl ainaui_slider_value_from_x
    cmp w0, #255
    b.ne fail

    // 3. clipped fb_draw fill_rect (16x16 FB, fill (-2, 2, 6, 4) -> clips to (0,2,4,4))
    ADR_ABS x0, fb_info_s
    ADR_ABS x1, fb_mem
    str x1, [x0, #FB_OFF_ADDR_U64]
    mov w2, #16
    str w2, [x0, #FB_OFF_WIDTH_U32]
    str w2, [x0, #FB_OFF_HEIGHT_U32]
    mov w2, #64                      // stride = 16 * 4
    str w2, [x0, #FB_OFF_STRIDE_U32]

    mov w1, #-2
    mov w2, #2
    mov w3, #6
    mov w4, #4
    LOAD32 w5, 0xFFD47800
    bl ainaui_fb_fill_rect

    // pixel (0, 2) must be filled, pixel (4, 2) must stay 0
    ADR_ABS x9, fb_mem
    ldr w10, [x9, #(2 * 64 + 0)]
    LOAD32 w11, 0xFFD47800
    mov w21, #8
    cmp w10, w11
    b.ne fail
    ldr w10, [x9, #(2 * 64 + 16)]
    cbnz w10, fail

    // 4. mtk_uart returns ENODEV when unbound
    bl mtk_uart_init
    mov w21, #9
    cmp w0, #ENODEV
    b.ne fail

    ADR_ABS x0, msg_pass
    bl put_str
halt:
    wfe
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl put_str
    LOAD32 x1, PL011_BASE
    add w21, w21, #'0'
    str w21, [x1]
    mov w2, #'\r'
    str w2, [x1]
    mov w2, #'\n'
    str w2, [x1]
    b halt

put_str:
    LOAD32 x1, PL011_BASE
1:
    ldrb w2, [x0], #1
    cbz w2, 2f
    str w2, [x1]
    b 1b
2:
    ret
