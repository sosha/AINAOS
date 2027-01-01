// tests/harnesses/test_phase12.S — Full end-to-end modular Stoundi UI <-> daemon test!
// Exercises: mtk_i2c_ops unbound guard, screen_mgr -> gui/screens/stoundi.S ->
// keyboard widget -> stoundi_client -> SHM -> user/services/stoundi_daemon/daemon.S ->
// reply polled back into Stoundi UI -> HOME button returns to screen 6.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/stoundi_abi.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
fake_shm:
    .zero 512

.section .data
.balign 8
home_desc:
    .word 6, 0
    .quad 0, 0, 0, 0, 0

.section .rodata
.balign 4
msg_q:       .asciz "q"
msg_reply:   .asciz "Stoundi real reply!"
msg_pass:    .asciz "PHASE12_TEST: PASS\r\n"
msg_fail:    .asciz "PHASE12_TEST: FAIL\r\n"

// The interaction harness does not render a framebuffer. Supply no-op drawing
// hooks so the production Stoundi screen can keep its real renderer linked.
.section .bss
.balign 4
.global g_ui_fb_width
g_ui_fb_width: .zero 4

.section .text
.global gui_fb_init
gui_fb_init:
    mov x0, #0
    mov x1, #1440
    mov x2, #2560
    mov x3, #5760
    ret
.global gui_fb_clear
gui_fb_clear: ret
.global gui_fb_draw_rect
gui_fb_draw_rect: ret
.global gui_fb_draw_text
gui_fb_draw_text: ret

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. mtk_i2c_ops safely returns ENODEV when unbound
    bl mtk_i2c_op_init
    mov w21, #1
    cmp w0, #ENODEV
    b.ne fail

    // 2. Init SHM daemon + client
    ADR_ABS x0, fake_shm
    bl stoundi_daemon_init_shm
    mov w21, #2
    cbnz w0, fail

    ADR_ABS x0, fake_shm
    mov x1, #0                       // no IPC notify fn needed in single-threaded test
    bl stoundi_client_init

    // 3. Register HOME (6) and Stoundi (12) in screen_mgr and enter Stoundi
    bl ainaui_screen_mgr_init
    ADR_ABS x0, home_desc
    bl ainaui_screen_register
    ADR_ABS x0, g_stoundi_screen_desc
    bl ainaui_screen_register
    mov w0, #12
    bl ainaui_screen_set
    mov w21, #3
    cbnz w0, fail

    // 4. Tap 'q' (row0 col0: x=50, y=1350) then tap ASK (x=1100, y=2060)
    mov w0, #50
    mov w1, #1350
    bl ainaui_screen_tap
    mov w21, #4
    cmp w0, #'q'
    b.ne fail

    bl stoundi_ui_get_prompt
    ADR_ABS x1, msg_q
    bl lib_str_eq
    cmp w0, #1
    b.ne fail

    mov w0, #1100
    mov w1, #2060
    bl ainaui_screen_tap
    mov w21, #5
    cmp w0, #202                     // ASK
    b.ne fail

    bl stoundi_ui_get_state
    cmp w0, #1                       // thinking
    b.ne fail

    // 5. Step pure EL0 daemon loop once -> runs fake_infer -> writes reply + ack
    ADR_ABS x0, fake_shm
    ADR_ABS x1, fake_infer
    bl stoundi_daemon_step
    mov w21, #6
    cmp w0, #1                       // 1 request served
    b.ne fail

    // 6. Tick Stoundi screen -> polls reply into state 2
    bl stoundi_on_tick
    bl stoundi_ui_get_state
    mov w21, #7
    cmp w0, #2                       // reply ready
    b.ne fail

    bl stoundi_ui_get_reply
    ADR_ABS x1, msg_reply
    bl lib_str_eq
    cmp w0, #1
    b.ne fail

    // 7. Tap HOME header button (x=100, y=80) -> returns to screen 6
    mov w0, #100
    mov w1, #80
    bl ainaui_screen_tap
    mov w21, #8
    cmp w0, #203
    b.ne fail
    bl ainaui_screen_get
    cmp w0, #6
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

fake_infer:
    stp x29, x30, [sp, #-16]!
    mov x0, x1                       // dst = reply_buf
    ADR_ABS x1, msg_reply
    bl lib_str_copy
    mov w0, #E_OK
    ldp x29, x30, [sp], #16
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
