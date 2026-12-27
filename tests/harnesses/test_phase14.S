// tests/harnesses/test_phase14.S — Full end-to-end modular runtime loop test:
//   input_fake -> runtime_step -> input_core SPSC ring -> input_router ->
//   screen_mgr -> gui/screens/settings.S -> slider -> panel_null -> sys_shutdown!

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/board_desc.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
g_pwr_called:
    .zero 4

.section .data
.balign 8
fake_pwr_ops:
    .quad on_poweroff
    .quad 0
    .quad 0
    .quad 0

.section .rodata
.balign 4
msg_pass: .asciz "PHASE14_TEST: PASS\r\n"
msg_fail: .asciz "PHASE14_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // Wire QEMU g_board_desc with input_fake + panel_null
    ADR_ABS x19, g_board_desc
    ADR_ABS x9, g_input_fake_touch_ops
    str x9, [x19, #BD_OFF_TOUCH_OPS_U64]
    ADR_ABS x9, g_panel_null_ops
    str x9, [x19, #BD_OFF_PANEL_OPS_U64]

    // Init core via portable kernel_boot_main
    mov x0, x19
    mov w1, #0
    bl kernel_boot_main
    mov w21, #1
    cbnz w0, fail

    // Wire runtime, input_router, power, and Settings screen (11)
    mov x0, x19
    mov x1, #0
    bl runtime_init
    mov x0, #0
    mov x1, #0
    bl ainaui_input_router_init
    ADR_ABS x0, g_panel_null_ops
    bl settings_bind_panel_ops
    mov x0, #0
    ADR_ABS x1, g_panel_null_ops
    mov x2, #0
    ADR_ABS x3, fake_pwr_ops
    bl power_init

    ADR_ABS x0, g_settings_screen_desc
    bl ainaui_screen_register
    mov w0, #11
    bl ainaui_screen_set
    mov w21, #2
    cbnz w0, fail

    // 1. Inject midpoint tap on brightness slider (x=720, y=1060)
    mov w0, #720
    mov w1, #1060
    bl input_fake_inject_tap
    mov w0, #4
    bl runtime_step
    mov w21, #3
    cmp w0, #1                       // 1 event processed
    b.ne fail
    bl settings_get_brightness
    cmp w0, #127                     // (720-120)/1200 * 255 = 127
    b.ne fail

    // 2. Inject tap on Power Off button (x=300, y=1550) -> invokes sys_shutdown
    mov w0, #300
    mov w1, #1550
    bl input_fake_inject_tap
    mov w0, #4
    bl runtime_step
    mov w21, #4
    cmp w0, #1
    b.ne fail
    ADR_ABS x9, g_pwr_called
    ldr w10, [x9]
    cmp w10, #1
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

on_poweroff:
    ADR_ABS x9, g_pwr_called
    mov w10, #1
    str w10, [x9]
    ret

put_str:
    LOAD32 x1, PL011_BASE
1:
    ldrb w2, [x0], #1
    cbz w2, 2f
    str w2, [x1]
    b 1b
2:
    ret
