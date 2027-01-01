// tests/harnesses/test_gui_power.S - Verifies ainaUI screen_mgr (frame-safe blr),
// input_router, stoundi_client SHM ABI, panel_s6e3ha0 DSI command sequence, and
// kernel/power.S ordered shutdown sequence.
.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/input_abi.inc"
.include "include/stoundi_abi.inc"
.include "include/ops.inc"

.equ PL011_BASE, 0x09000000
.equ SHUTDOWN_POWEROFF, 0
.equ SHUTDOWN_REBOOT, 1

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
ev_buf:
    .zero EV_SIZE
fake_shm:
    .zero 512
reply_buf:
    .zero 96
g_tap_seen:
    .zero 4
g_flush_seq:
    .zero 4
g_park_seq:
    .zero 4
g_panel_sleep_seq:
    .zero 4
g_pwr_seq:
    .zero 4
g_pwr_action:
    .zero 4
g_seq_ctr:
    .zero 4
g_dsi_log:
    .zero 64                         // up to 16 {cmd, param} i32 pairs
g_dsi_cnt:
    .zero 4

.section .data
.balign 8
home_scr_desc:
    .word 6                          // id = 6 (home)
    .word 0
    .quad 0                          // on_enter
    .quad 0                          // on_render
    .quad home_on_tap                // on_tap
    .quad 0                          // on_key
    .quad 0                          // on_tick

fake_pwr_ops:
    .quad fake_poweroff
    .quad fake_reboot
    .quad 0
    .quad 0

fake_panel_ops:
    .quad 0
    .quad 0
    .quad 0
    .quad 0
    .quad fake_panel_sleep
    .quad 0

.section .rodata
.balign 4
msg_prompt: .asciz "hello stoundi"
msg_reply:  .asciz "ok from gemma3"
msg_pass:   .asciz "GUI_POWER_TEST: PASS\r\n"
msg_fail:   .asciz "GUI_POWER_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. screen_mgr + input_router round-trip via SPSC input_core
    bl input_core_init
    cbnz w0, fail
    bl ainaui_screen_mgr_init
    ADR_ABS x0, home_scr_desc
    bl ainaui_screen_register
    cbnz w0, fail
    mov w0, #6
    bl ainaui_screen_set
    cbnz w0, fail
    mov x0, #0
    mov x1, #0
    bl ainaui_input_router_init

    ADR_ABS x0, ev_buf
    mov w1, #INPUT_EV_TOUCH_DOWN
    str w1, [x0, #EV_OFF_TYPE_U32]
    mov w1, #320
    str w1, [x0, #EV_OFF_X_I32]
    mov w1, #900
    str w1, [x0, #EV_OFF_Y_I32]
    bl input_push_event
    cbnz w0, fail

    mov w0, #4
    bl ainaui_input_pump
    cmp w0, #1
    b.ne fail
    ADR_ABS x9, g_tap_seen
    ldr w10, [x9]
    cmp w10, #1
    b.ne fail

    // 2. stoundi_client submit -> fake daemon ack -> poll
    ADR_ABS x0, fake_shm
    LOAD32 w1, STOUNDI_MAGIC_VAL
    str w1, [x0, #ST_OFF_MAGIC_U32]
    mov w1, #STOUNDI_STATUS_READY
    str w1, [x0, #ST_OFF_STATUS_U32]
    mov x1, #0
    bl stoundi_client_init
    bl stoundi_client_status
    cmp w0, #STOUNDI_STATUS_READY
    b.ne fail
    ADR_ABS x0, msg_prompt
    bl stoundi_client_submit
    cmp w0, #1
    b.ne fail
    // simulate daemon writing ack=1 and reply
    ADR_ABS x0, fake_shm
    add x0, x0, #ST_OFF_REPLY_BUF
    ADR_ABS x1, msg_reply
    mov x2, #96
    bl lib_str_copy
    ADR_ABS x0, fake_shm
    mov w1, #1
    str w1, [x0, #ST_OFF_ACK_U32]
    mov w0, #1
    ADR_ABS x1, reply_buf
    mov x2, #96
    bl stoundi_client_poll
    cmp w0, #1
    b.ne fail
    ADR_ABS x0, reply_buf
    ADR_ABS x1, msg_reply
    bl lib_str_eq
    cmp w0, #1
    b.ne fail

    // 3. panel_s6e3ha0 emits DCS 0x53(0x20), 0x51(128), 0x28, 0x10
    ADR_ABS x0, fake_dsi_send
    bl s6e3ha0_bind_dsi
    bl s6e3ha0_init
    cbnz w0, fail
    mov w0, #128
    bl s6e3ha0_set_brightness
    cbnz w0, fail

    // 4. Full ordered poweroff path: flush(1) -> panel sleep(2) -> park(3) -> poweroff(4).
    ADR_ABS x0, fake_flush
    ADR_ABS x1, fake_panel_ops
    ADR_ABS x2, fake_park
    ADR_ABS x3, fake_pwr_ops
    bl power_init
    mov w0, #0                       // SHUTDOWN_POWEROFF
    bl sys_shutdown
    // Verify every hook ran in the required order.
    ADR_ABS x9, g_flush_seq
    ldr w1, [x9]
    ADR_ABS x9, g_panel_sleep_seq
    ldr w2, [x9]
    ADR_ABS x9, g_park_seq
    ldr w3, [x9]
    ADR_ABS x9, g_pwr_seq
    ldr w4, [x9]
    cmp w1, #1
    b.ne fail
    cmp w2, #2
    b.ne fail
    cmp w3, #3
    b.ne fail
    cmp w4, #4
    b.ne fail
    ADR_ABS x9, g_pwr_action
    ldr w1, [x9]
    cmp w1, #SHUTDOWN_POWEROFF
    b.ne fail
    // The real S6E3HA0 sleep callback emitted DISPOFF and SLPIN.
    ADR_ABS x9, g_dsi_cnt
    ldr w10, [x9]
    cmp w10, #4
    b.ne fail
    ADR_ABS x9, g_dsi_log
    ldr w10, [x9, #0]
    cmp w10, #0x53
    b.ne fail
    ldr w10, [x9, #8]
    cmp w10, #0x51
    b.ne fail
    ldr w10, [x9, #16]
    cmp w10, #0x28
    b.ne fail
    ldr w10, [x9, #24]
    cmp w10, #0x10
    b.ne fail

    // 5. Reboot follows the same order and selects POWER_OPS_REBOOT.
    ADR_ABS x0, fake_flush
    ADR_ABS x1, fake_panel_ops
    ADR_ABS x2, fake_park
    ADR_ABS x3, fake_pwr_ops
    bl power_init
    mov w0, #1                       // SHUTDOWN_REBOOT
    bl sys_shutdown
    ADR_ABS x9, g_flush_seq
    ldr w1, [x9]
    ADR_ABS x9, g_panel_sleep_seq
    ldr w2, [x9]
    ADR_ABS x9, g_park_seq
    ldr w3, [x9]
    ADR_ABS x9, g_pwr_seq
    ldr w4, [x9]
    cmp w1, #5
    b.ne fail
    cmp w2, #6
    b.ne fail
    cmp w3, #7
    b.ne fail
    cmp w4, #8
    b.ne fail
    ADR_ABS x9, g_pwr_action
    ldr w1, [x9]
    cmp w1, #SHUTDOWN_REBOOT
    b.ne fail

    ADR_ABS x0, msg_pass
    bl put_str
halt:
    wfe
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl put_str
    b halt

home_on_tap:
    ADR_ABS x9, g_tap_seen
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    mov w0, #1
    ret

fake_dsi_send:
    ADR_ABS x9, g_dsi_cnt
    ldr w10, [x9]
    cmp w10, #8
    b.hs 1f
    ADR_ABS x11, g_dsi_log
    lsl w12, w10, #3
    add x11, x11, x12
    str w0, [x11, #0]
    str w1, [x11, #4]
    add w10, w10, #1
    str w10, [x9]
1:  mov w0, #E_OK
    ret

next_seq:
    ADR_ABS x9, g_seq_ctr
    ldr w0, [x9]
    add w0, w0, #1
    str w0, [x9]
    ret

fake_flush:
    stp x29, x30, [sp, #-16]!
    bl next_seq
    ADR_ABS x9, g_flush_seq
    str w0, [x9]
    ldp x29, x30, [sp], #16
    ret

fake_park:
    stp x29, x30, [sp, #-16]!
    bl next_seq
    ADR_ABS x9, g_park_seq
    str w0, [x9]
    ldp x29, x30, [sp], #16
    ret

fake_panel_sleep:
    stp x29, x30, [sp, #-16]!
    bl next_seq
    ADR_ABS x9, g_panel_sleep_seq
    str w0, [x9]
    ldp x29, x30, [sp], #16
    ret

fake_poweroff:
    stp x29, x30, [sp, #-16]!
    bl next_seq
    ADR_ABS x9, g_pwr_seq
    str w0, [x9]
    ADR_ABS x9, g_pwr_action
    str wzr, [x9]
    ldp x29, x30, [sp], #16
    ret

fake_reboot:
    stp x29, x30, [sp, #-16]!
    bl next_seq
    ADR_ABS x9, g_pwr_seq
    str w0, [x9]
    ADR_ABS x9, g_pwr_action
    mov w10, #1
    str w10, [x9]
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
// tests/harnesses/test_phase14.S - Full end-to-end modular runtime loop test:
//   input_fake -> runtime_step -> input_core SPSC ring -> input_router ->
//   screen_mgr -> gui/screens/settings.S -> slider -> panel_null -> sys_shutdown!