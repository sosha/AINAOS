// drivers/display/panel_s6e3ha0.S — Samsung S6E3HA0 AMOLED panel_ops backend.
//
// Hardware truth (confirmed 2026-12-22 on BLU Pure XL):
//   The S6E3HA0 panel ignores DISP_PWM0 duty writes; brightness and display
//   power are controlled via MIPI DSI DCS commands:
//     0x51 WRDISBV  — Write Display Brightness (1 byte 0..255)
//     0x53 WRCTRLD  — Write Control Display (0x20 = brightness ctrl on)
//     0x28 DISPOFF  — Display Off
//     0x10 SLPIN    — Sleep In
//     0x11 SLPOUT   — Sleep Out
//     0x29 DISPON   — Display On
//
// Decoupled from SoC DSI host MMIO: consumes a pluggable dsi_send_fn callback
//   fn(w0 = dcs_cmd, w1 = param_or_neg1) -> w0 = E_OK / -errno
// so the exact same panel driver works on MT6795 and any future DSI board.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.equ DCS_SLPIN,     0x10
.equ DCS_SLPOUT,    0x11
.equ DCS_DISPOFF,   0x28
.equ DCS_DISPON,    0x29
.equ DCS_WRDISBV,   0x51
.equ DCS_WRCTRLD,   0x53

.section .bss
BSS_U64 g_s6e3ha0_dsi_send_fn
BSS_U32 g_s6e3ha0_brightness
BSS_U32 g_s6e3ha0_power_state       // 0=sleep, 1=blank, 2=on

.section .data
.balign 8
.global g_panel_s6e3ha0_ops
.type g_panel_s6e3ha0_ops, @object
g_panel_s6e3ha0_ops:
    .quad s6e3ha0_init
    .quad s6e3ha0_set_brightness
    .quad s6e3ha0_blank
    .quad s6e3ha0_unblank
    .quad s6e3ha0_sleep
    .quad s6e3ha0_wake
    .quad s6e3ha0_get_power_state
    .quad s6e3ha0_set_power_state
.size g_panel_s6e3ha0_ops, PANEL_OPS_SIZE

.section .text

// s6e3ha0_bind_dsi(x0 = dsi_send_fn)
FUNC_BEGIN s6e3ha0_bind_dsi
    ADR_ABS x9, g_s6e3ha0_dsi_send_fn
    str x0, [x9]
    ret
FUNC_END s6e3ha0_bind_dsi

.type dsi_emit, @function
dsi_emit:
    ADR_ABS x9, g_s6e3ha0_dsi_send_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:
    mov w0, #ENODEV
    ret

FUNC_BEGIN s6e3ha0_init
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADR_ABS x9, g_s6e3ha0_power_state
    mov w10, #2
    str w10, [x9]
    mov w0, #DCS_WRCTRLD
    mov w1, #0x20                    // enable brightness control bit (BCTRL)
    bl dsi_emit
    ldp x29, x30, [sp], #16
    ret
FUNC_END s6e3ha0_init

FUNC_BEGIN s6e3ha0_set_brightness
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cmp w0, #255
    mov w1, #255
    csel w1, w1, w0, hi
    ADR_ABS x9, g_s6e3ha0_brightness
    str w1, [x9]
    mov w0, #DCS_WRDISBV
    bl dsi_emit
    ldp x29, x30, [sp], #16
    ret
FUNC_END s6e3ha0_set_brightness

FUNC_BEGIN s6e3ha0_blank
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w0, #DCS_DISPOFF
    mov w1, #-1
    bl dsi_emit
    cbnz w0, 1f
    ADR_ABS x9, g_s6e3ha0_power_state
    mov w10, #1
    str w10, [x9]
1:
    ldp x29, x30, [sp], #16
    ret
FUNC_END s6e3ha0_blank

FUNC_BEGIN s6e3ha0_unblank
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w0, #DCS_DISPON
    mov w1, #-1
    bl dsi_emit
    cbnz w0, 1f
    ADR_ABS x9, g_s6e3ha0_power_state
    mov w10, #2
    str w10, [x9]
1:
    ldp x29, x30, [sp], #16
    ret
FUNC_END s6e3ha0_unblank

FUNC_BEGIN s6e3ha0_sleep
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w0, #DCS_DISPOFF
    mov w1, #-1
    bl dsi_emit
    cbnz w0, 1f
    mov w0, #DCS_SLPIN
    mov w1, #-1
    bl dsi_emit
    cbnz w0, 1f
    ADR_ABS x9, g_s6e3ha0_power_state
    mov w10, #1
    str w10, [x9]
1:
    ldp x29, x30, [sp], #16
    ret
FUNC_END s6e3ha0_sleep

FUNC_BEGIN s6e3ha0_wake
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w0, #DCS_SLPOUT
    mov w1, #-1
    bl dsi_emit
    cbnz w0, 1f
    mov w0, #DCS_DISPON
    mov w1, #-1
    bl dsi_emit
    cbnz w0, 1f
    ADR_ABS x9, g_s6e3ha0_power_state
    str wzr, [x9]
1:
    ldp x29, x30, [sp], #16
    ret
FUNC_END s6e3ha0_wake

// s6e3ha0_get_power_state() -> w0 = 0=sleep, 1=blank, 2=on
FUNC_BEGIN s6e3ha0_get_power_state
    ADR_ABS x9, g_s6e3ha0_power_state
    ldr w0, [x9]
    ret
FUNC_END s6e3ha0_get_power_state

// s6e3ha0_set_power_state(w0 = target_state: 0=sleep, 1=blank, 2=on)
FUNC_BEGIN s6e3ha0_set_power_state
    cmp w0, #2
    b.eq s6e3ha0_wake
    cmp w0, #1
    b.eq s6e3ha0_blank
    cmp w0, #0
    b.eq s6e3ha0_sleep
    mov w0, #EINVAL
    ret
FUNC_END s6e3ha0_set_power_state
