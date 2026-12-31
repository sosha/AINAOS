// tests/harnesses/test_phase10.S — Tests rmi4_decode_f12_rec (real BLU Pure XL
// 8-byte record format), llm_format_chat_prompt (gemma3/qwen2/llama), and card widget.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/input_abi.inc"
.include "include/fb_abi.inc"
.include "include/theme.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
prev_down:  .zero 8
ev_out:     .zero EV_SIZE
prompt_out: .zero 128
fb_mem:     .zero (16 * 16 * 4)
fb_info_s:  .zero FB_INFO_SIZE

.section .rodata
.balign 4
// Real F12 8-byte record format: [status=1][x_lo][x_hi][y_lo][y_hi][z=5][wx][wy]
// x = 0x02D0 (720), y = 0x0500 (1280), z = 5
f12_down:  .byte 0x01, 0xD0, 0x02, 0x00, 0x05, 0x05, 0x01, 0x01
f12_up:    .byte 0x00, 0xD0, 0x02, 0x00, 0x05, 0x00, 0x00, 0x00
// Out-of-bounds test: x = 2000 -> clamp to 1439, y = 3000 -> clamp to 2559
f12_oob:   .byte 0x01, 0xD0, 0x07, 0xB8, 0x0B, 0x04, 0x01, 0x01
user_msg:  .asciz "hi"
exp_g3:    .asciz "<start_of_turn>user\nhi<end_of_turn>\n<start_of_turn>model\n"
exp_qw:    .asciz "<|im_start|>user\nhi<|im_end|>\n<|im_start|>assistant\n"
exp_ll:    .asciz "<|user|>\nhi</s>\n<|assistant|>\n"
msg_pass:  .asciz "PHASE10_TEST: PASS\r\n"
msg_fail:  .asciz "PHASE10_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. F12 down edge: (720, 1280)
    ADR_ABS x0, f12_down
    mov w1, #1440
    mov w2, #2560
    ADR_ABS x3, prev_down
    ADR_ABS x4, ev_out
    mov x5, #1000
    bl rmi4_decode_f12_rec
    mov w21, #1
    cmp w0, #1
    b.ne fail
    ADR_ABS x4, ev_out
    ldr w6, [x4, #EV_OFF_TYPE_U32]
    cmp w6, #INPUT_EV_TOUCH_DOWN
    b.ne fail
    ldr w6, [x4, #EV_OFF_X_I32]
    cmp w6, #720
    b.ne fail
    ldr w6, [x4, #EV_OFF_Y_I32]
    cmp w6, #1280
    b.ne fail

    // 2. F12 hold with OOB coords -> TOUCH_MOVE clamped to (1439, 2559)
    ADR_ABS x0, f12_oob
    mov w1, #1440
    mov w2, #2560
    ADR_ABS x3, prev_down
    ADR_ABS x4, ev_out
    mov x5, #1020
    bl rmi4_decode_f12_rec
    mov w21, #2
    cmp w0, #1
    b.ne fail
    ADR_ABS x4, ev_out
    ldr w6, [x4, #EV_OFF_TYPE_U32]
    cmp w6, #INPUT_EV_TOUCH_MOVE
    b.ne fail
    ldr w6, [x4, #EV_OFF_X_I32]
    cmp w6, #1439
    b.ne fail
    ldr w6, [x4, #EV_OFF_Y_I32]
    cmp w6, #2559
    b.ne fail

    // 3. F12 release -> TOUCH_UP, then idle UP -> 0 (no event)
    ADR_ABS x0, f12_up
    mov w1, #1440
    mov w2, #2560
    ADR_ABS x3, prev_down
    ADR_ABS x4, ev_out
    mov x5, #1050
    bl rmi4_decode_f12_rec
    mov w21, #3
    cmp w0, #1
    b.ne fail
    ADR_ABS x4, ev_out
    ldr w6, [x4, #EV_OFF_TYPE_U32]
    cmp w6, #INPUT_EV_TOUCH_UP
    b.ne fail
    ADR_ABS x0, f12_up
    ADR_ABS x3, prev_down
    ADR_ABS x4, ev_out
    bl rmi4_decode_f12_rec
    cbnz w0, fail

    // 4. chat_tmpl exact output for gemma3, qwen2, llama
    mov w0, #1
    ADR_ABS x1, user_msg
    ADR_ABS x2, prompt_out
    mov x3, #128
    bl llm_format_chat_prompt
    ADR_ABS x0, prompt_out
    ADR_ABS x1, exp_g3
    bl lib_str_eq
    mov w21, #4
    cmp w0, #1
    b.ne fail

    mov w0, #2
    ADR_ABS x1, user_msg
    ADR_ABS x2, prompt_out
    mov x3, #128
    bl llm_format_chat_prompt
    ADR_ABS x0, prompt_out
    ADR_ABS x1, exp_qw
    bl lib_str_eq
    mov w21, #5
    cmp w0, #1
    b.ne fail

    mov w0, #3
    ADR_ABS x1, user_msg
    ADR_ABS x2, prompt_out
    mov x3, #128
    bl llm_format_chat_prompt
    ADR_ABS x0, prompt_out
    ADR_ABS x1, exp_ll
    bl lib_str_eq
    mov w21, #6
    cmp w0, #1
    b.ne fail

    // 5. ainaui_card_draw with top accent stripe
    ADR_ABS x0, fb_info_s
    ADR_ABS x1, fb_mem
    str x1, [x0, #FB_OFF_ADDR_U64]
    mov w2, #16
    str w2, [x0, #FB_OFF_WIDTH_U32]
    str w2, [x0, #FB_OFF_HEIGHT_U32]
    mov w2, #64
    str w2, [x0, #FB_OFF_STRIDE_U32]
    mov w1, #2
    mov w2, #2
    mov w3, #8
    mov w4, #8
    LOAD32 w5, AINAUI_C_CARD
    LOAD32 w6, AINAUI_C_BLUE
    bl ainaui_card_draw
    // row 2 col 2 = accent, row 6 col 2 = card bg
    ADR_ABS x9, fb_mem
    ldr w10, [x9, #(2 * 64 + 8)]
    LOAD32 w11, AINAUI_C_BLUE
    mov w21, #7
    cmp w10, w11
    b.ne fail
    ldr w10, [x9, #(6 * 64 + 8)]
    LOAD32 w11, AINAUI_C_CARD
    cmp w10, w11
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
