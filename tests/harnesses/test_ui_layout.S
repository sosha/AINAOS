// End-to-end XML layout -> screen_mgr hit -> Subject -> dirty rect test.
.include "include/asm_macros.inc"

.equ PL011_BASE, 0x09000000
.equ SETTINGS_ID, 11
.equ BRIGHTNESS_HIT, 60

.section .bss
.balign 16
stack_bottom: .zero 8192
stack_top:
.balign 16
g_rect_out: .zero 16

.section .data
.balign 8
g_brightness_subject:
    .word 1, 0
    .quad 128
    .word 0, 0
    .quad 0
    .quad ui_layout_settings_widgets + 96

.section .rodata
msg_pass: .asciz "UI_LAYOUT_TEST: PASS\r\n"
msg_fail: .asciz "UI_LAYOUT_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0
    mov w0, #1440
    mov w1, #2560
    bl ainaui_dirty_reset
    bl ainaui_subject_init
    ADR_ABS x0, g_brightness_subject
    bl ainaui_subject_register
    cbnz w0, fail
    bl ainaui_screen_mgr_init
    ADR_ABS x0, g_ui_layout_settings_screen_desc
    bl ainaui_screen_register
    cbnz w0, fail
    mov w0, #SETTINGS_ID
    bl ainaui_screen_set
    cbnz w0, fail
    // Brightness slider from settings.xml is [48,376,1344,140], hit=60.
    mov w0, #100
    mov w1, #400
    bl ainaui_screen_tap
    cmp w0, #BRIGHTNESS_HIT
    b.ne fail
    mov w0, #1
    mov w1, #200
    bl ainaui_subject_set_u32
    cbnz w0, fail
    mov w0, #1
    bl ainaui_subject_get_u32
    cmp w0, #200
    b.ne fail
    ADR_ABS x0, g_rect_out
    bl ainaui_dirty_get
    cmp w0, #1
    b.ne fail
    ADR_ABS x9, g_rect_out
    ldr w10, [x9, #0]
    cmp w10, #48
    b.ne fail
    ldr w10, [x9, #4]
    cmp w10, #376
    b.ne fail
    ldr w10, [x9, #8]
    cmp w10, #1344
    b.ne fail
    ldr w10, [x9, #12]
    cmp w10, #140
    b.ne fail
    ADR_ABS x0, msg_pass
    bl puts
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl puts
halt:
    wfe
    b halt

puts:
    ADR_ABS x9, PL011_BASE
1:
    ldrb w10, [x0], #1
    cbz w10, 2f
    str w10, [x9]
    b 1b
2:
    ret
