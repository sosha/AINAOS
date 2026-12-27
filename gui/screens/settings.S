// gui/screens/settings.S — Modular āinaUI Settings screen (screen 11).
// Drives brightness/screen-off strictly through panel_ops (DSI S6E3HA0 on
// MT6795, null on QEMU) and power-off/reboot strictly through kernel/power.S
// (PSCI primary + platform fallback). Zero direct MMIO or hal calls!

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.equ SETTINGS_SCREEN_ID,  11
.equ SET_HIT_BRIGHT_SLIDER, 60
.equ SET_HIT_SCREEN_OFF,    61
.equ SET_HIT_POWEROFF,      62
.equ SET_HIT_REBOOT,        63
.equ SET_HIT_HOME,          203

// Slider geometry (1440x2560 panel)
.equ SET_SLIDER_X,        120
.equ SET_SLIDER_W,        1200
.equ SET_SLIDER_Y,        1000
.equ SET_SLIDER_H,        140

.section .bss
BSS_U64 g_set_panel_ops
BSS_U32 g_set_brightness             // 0..255

.section .data
.balign 8
.global g_settings_screen_desc
.type g_settings_screen_desc, @object
g_settings_screen_desc:
    .word SETTINGS_SCREEN_ID
    .word 0
    .quad 0                          // on_enter
    .quad 0                          // on_render
    .quad settings_on_tap
    .quad 0                          // on_key
    .quad 0                          // on_tick
.size g_settings_screen_desc, 48

.section .text

// settings_bind_panel_ops(x0 = panel_ops*)
FUNC_BEGIN settings_bind_panel_ops
    ADR_ABS x9, g_set_panel_ops
    str x0, [x9]
    ret
FUNC_END settings_bind_panel_ops

FUNC_BEGIN settings_get_brightness
    ADR_ABS x9, g_set_brightness
    ldr w0, [x9]
    ret
FUNC_END settings_get_brightness

// settings_on_tap(w0 = tap_x, w1 = tap_y) -> w0 = hit_id
FUNC_BEGIN settings_on_tap
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0
    mov w20, w1

    // HOME header button: (24, 24, 200, 120)
    mov w2, #24
    mov w3, #24
    mov w4, #200
    mov w5, #120
    bl lib_rect_contains
    cbnz w0, set_home

    // Brightness slider: (SET_SLIDER_X, SET_SLIDER_Y, SET_SLIDER_W, SET_SLIDER_H)
    mov w0, w19
    mov w1, w20
    mov w2, #SET_SLIDER_X
    mov w3, #SET_SLIDER_Y
    mov w4, #SET_SLIDER_W
    mov w5, #SET_SLIDER_H
    bl lib_rect_contains
    cbnz w0, set_bright

    // Screen Off button: (120, 1240, 1200, 140)
    mov w0, w19
    mov w1, w20
    mov w2, #120
    mov w3, #1240
    mov w4, #1200
    mov w5, #140
    bl lib_rect_contains
    cbnz w0, set_scroff

    // Power Off button: (120, 1480, 580, 140)
    mov w0, w19
    mov w1, w20
    mov w2, #120
    mov w3, #1480
    mov w4, #580
    mov w5, #140
    bl lib_rect_contains
    cbnz w0, set_poweroff

    // Reboot button: (740, 1480, 580, 140)
    mov w0, w19
    mov w1, w20
    mov w2, #740
    mov w3, #1480
    mov w4, #580
    mov w5, #140
    bl lib_rect_contains
    cbnz w0, set_reboot

    mov w0, #0
    b set_ret

set_bright:
    mov w0, w19
    mov w1, #SET_SLIDER_X
    mov w2, #SET_SLIDER_W
    mov w3, #255
    bl ainaui_slider_value_from_x
    ADR_ABS x9, g_set_brightness
    str w0, [x9]
    ADR_ABS x9, g_set_panel_ops
    ldr x10, [x9]
    cbz x10, 1f
    ldr x11, [x10, #PANEL_OPS_SET_BRIGHTNESS]
    cbz x11, 1f
    blr x11
1:  mov w0, #SET_HIT_BRIGHT_SLIDER
    b set_ret

set_scroff:
    ADR_ABS x9, g_set_panel_ops
    ldr x10, [x9]
    cbz x10, 2f
    ldr x11, [x10, #PANEL_OPS_SLEEP]
    cbz x11, 2f
    blr x11
2:  mov w0, #SET_HIT_SCREEN_OFF
    b set_ret

set_poweroff:
    mov w0, #0                       // SHUTDOWN_POWEROFF
    bl sys_shutdown
    mov w0, #SET_HIT_POWEROFF
    b set_ret

set_reboot:
    mov w0, #1                       // SHUTDOWN_REBOOT
    bl sys_shutdown
    mov w0, #SET_HIT_REBOOT
    b set_ret

set_home:
    mov w0, #6
    bl ainaui_screen_set
    mov w0, #SET_HIT_HOME

set_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END settings_on_tap
