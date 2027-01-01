// tests/harnesses/test_phase17.S — Verifies MT6795 DSI0 CMDQ backend + S6E3HA0 panel_ops
// and g_board_desc-driven model arena bounds (MT6795 1 GiB arena vs QEMU ENODEV).

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/board_desc.inc"
.include "include/input_abi.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
.balign 16
g_fake_dsi:
    .zero 0x240                      // covers +0x000..+0x200 (DSI_CMDQ[0])
g_arena_base:
    .zero 8
g_arena_size:
    .zero 8
g_touch_record_pending:
    .zero 4
g_touch_event:
    .zero EV_SIZE

.section .rodata
.balign 4
g_touch_record: .byte 1, 0xD0, 0x02, 0x00, 0x05, 5, 0, 0
msg_pass: .asciz "PHASE17_TEST: PASS\r\n"
msg_fail: .asciz "PHASE17_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0
    ADR_ABS x9, g_touch_record_pending
    mov w10, #1
    str w10, [x9]

    // 1. Unbound DSI send returns ENODEV
    mov w0, #0x29
    mov w1, #-1
    bl mtk_dsi_cmdq_send
    cmp w0, #ENODEV
    b.ne fail

    // 2. Bind fake RAM DSI register block and bind panel_s6e3ha0 -> mtk_dsi_cmdq_send
    ADR_ABS x0, g_fake_dsi
    bl mtk_dsi_cmdq_bind
    ADR_ABS x0, mtk_dsi_cmdq_send
    bl s6e3ha0_bind_dsi

    // 3. s6e3ha0_init() => WRCTRLD=0x20 => CMDQ[0] = 0x20531500, SIZE = 1, START = 1
    bl s6e3ha0_init
    cbnz w0, fail
    ADR_ABS x19, g_fake_dsi
    ldr w1, [x19, #0x200]
    movz w2, #0x1500
    movk w2, #0x2053, lsl #16
    cmp w1, w2
    b.ne fail
    ldr w1, [x19, #0x060]
    cmp w1, #1
    b.ne fail
    ldr w1, [x19, #0x000]
    cmp w1, #1
    b.ne fail

    // 4. s6e3ha0_set_brightness(0x80) => WRDISBV=0x80 => CMDQ[0] = 0x80511500
    mov w0, #0x80
    bl s6e3ha0_set_brightness
    cbnz w0, fail
    ldr w1, [x19, #0x200]
    movz w2, #0x1500
    movk w2, #0x8051, lsl #16
    cmp w1, w2
    b.ne fail

    // 5. s6e3ha0_blank() => DISPOFF => CMDQ[0] = 0x00280500
    bl s6e3ha0_blank
    cbnz w0, fail
    ldr w1, [x19, #0x200]
    movz w2, #0x0500
    movk w2, #0x0028, lsl #16
    cmp w1, w2
    b.ne fail

    // 6. s6e3ha0_sleep() => last cmd SLPIN => CMDQ[0] = 0x00100500
    bl s6e3ha0_sleep
    cbnz w0, fail
    ldr w1, [x19, #0x200]
    movz w2, #0x0500
    movk w2, #0x0010, lsl #16
    cmp w1, w2
    b.ne fail

    // 7. s6e3ha0_wake() => last cmd DISPON => CMDQ[0] = 0x00290500
    bl s6e3ha0_wake
    cbnz w0, fail
    ldr w1, [x19, #0x200]
    movz w2, #0x0500
    movk w2, #0x0029, lsl #16
    cmp w1, w2
    b.ne fail

    // 8. Busy bit stuck => EIO (-5)
    movz w1, #0x8000, lsl #16
    str w1, [x19, #0x00C]
    mov w0, #0x51
    mov w1, #0x10
    bl mtk_dsi_cmdq_send
    cmp w0, #EIO
    b.ne fail
    str wzr, [x19, #0x00C]

    // 9. Verify g_board_desc model arena bounds (MT6795 = 0x60000000, 0x40000000)
    ADR_ABS x0, g_board_desc
    ldr x1, [x0, #BD_OFF_MODEL_ARENA_BASE_U64]
    ldr x2, [x0, #BD_OFF_MODEL_ARENA_SIZE_U64]
    movz x3, #0x6000, lsl #16
    cmp x1, x3
    b.ne fail
    movz x3, #0x4000, lsl #16
    cmp x2, x3
    b.ne fail

    // 10. RMI4 source -> MT6795 touch_ops -> input_core queue.
    bl input_core_init
    cbnz w0, fail
    bl mt6795_touch_init
    cmp w0, #ENODEV
    b.ne fail
    ADR_ABS x0, test_touch_read_record
    bl mt6795_touch_bind_reader
    bl mt6795_touch_init
    cbnz w0, fail
    bl mt6795_touch_poll
    cbnz w0, fail
    ADR_ABS x0, g_touch_event
    bl input_pop_event
    cbnz w0, fail
    ADR_ABS x9, g_touch_event
    ldr w1, [x9, #EV_OFF_TYPE_U32]
    cmp w1, #INPUT_EV_TOUCH_DOWN
    b.ne fail
    ldr w1, [x9, #EV_OFF_X_I32]
    cmp w1, #720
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

// One-shot test transport source returning the documented eight-byte record.
test_touch_read_record:
    ADR_ABS x9, g_touch_record_pending
    ldr w10, [x9]
    cbz w10, 1f
    str wzr, [x9]
    ADR_ABS x9, g_touch_record
    ldr x10, [x9]
    str x10, [x0]
    mov w0, #E_OK
    ret
1:
    mov w0, #EAGAIN
    ret
