// tests/harnesses/test_phase18.S — Verifies modular āinaUI Home + Diag + Settings
// screen navigation through screen_mgr.S with runtime diag=0 vs diag=1 gating (#360).

.include "include/asm_macros.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:

.section .rodata
.balign 4
msg_pass: .asciz "PHASE18_TEST: PASS\r\n"
msg_fail: .asciz "PHASE18_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. Init screen_mgr and register Home (6), Diag (0), Settings (11)
    bl ainaui_screen_mgr_init
    ADR_ABS x0, g_home_screen_desc
    bl ainaui_screen_register
    cbnz w0, fail
    ADR_ABS x0, g_diag_screen_desc
    bl ainaui_screen_register
    cbnz w0, fail
    ADR_ABS x0, g_settings_screen_desc
    bl ainaui_screen_register
    cbnz w0, fail

    // 2. Start in demo mode (diag=0), switch to Home (6)
    mov w0, #0
    bl diag_init
    mov w0, #6
    bl ainaui_screen_set
    cbnz w0, fail
    bl home_get_enter_count
    cmp w0, #1
    b.ne fail

    // 3. Tapping Diag tile in demo mode (diag=0) must be ignored (hit=0, stay on 6)
    mov w0, #400
    mov w1, #1100
    bl ainaui_screen_tap
    cmp w0, #0
    b.ne fail
    bl ainaui_screen_get
    cmp w0, #6
    b.ne fail

    // 4. Tapping Settings tile -> switches to screen 11 (hit=28)
    mov w0, #400
    mov w1, #800
    bl ainaui_screen_tap
    cmp w0, #28
    b.ne fail
    bl ainaui_screen_get
    cmp w0, #11
    b.ne fail

    // 5. Return HOME from Settings -> back to screen 6
    mov w0, #100
    mov w1, #80
    bl ainaui_screen_tap
    cmp w0, #203
    b.ne fail
    bl ainaui_screen_get
    cmp w0, #6
    b.ne fail

    // 6. Enable runtime diag mode (diag=1), tap Diag tile -> switches to screen 0
    mov w0, #1
    bl diag_init
    mov w0, #400
    mov w1, #1100
    bl ainaui_screen_tap
    cmp w0, #29
    b.ne fail
    bl ainaui_screen_get
    cmp w0, #0
    b.ne fail
    bl diag_screen_get_enter_count
    cmp w0, #1
    b.ne fail

    // 7. Return HOME from Diag -> back to screen 6
    mov w0, #100
    mov w1, #80
    bl ainaui_screen_tap
    cmp w0, #204
    b.ne fail
    bl ainaui_screen_get
    cmp w0, #6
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
