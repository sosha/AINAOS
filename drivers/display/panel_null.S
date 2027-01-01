// drivers/display/panel_null.S — Recording null backend implementing panel_ops.
// Used on QEMU (and unit tests) to assert exact brightness/blank/sleep/wake calls
// without touching hardware registers.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.section .bss
BSS_U32 g_panel_null_brightness
BSS_U32 g_panel_null_state           // 0=off/sleep, 1=blank, 2=on
BSS_U32 g_panel_null_cmd_count

.section .data
.balign 8
.global g_panel_null_ops
.type g_panel_null_ops, @object
g_panel_null_ops:
    .quad panel_null_init
    .quad panel_null_set_brightness
    .quad panel_null_blank
    .quad panel_null_unblank
    .quad panel_null_sleep
    .quad panel_null_wake
    .quad panel_null_get_power_state
    .quad panel_null_set_power_state
.size g_panel_null_ops, PANEL_OPS_SIZE

.section .text

FUNC_BEGIN panel_null_init
    ADR_ABS x9, g_panel_null_brightness
    mov w10, #255
    str w10, [x9]
    ADR_ABS x9, g_panel_null_state
    mov w10, #2
    str w10, [x9]
    ADR_ABS x9, g_panel_null_cmd_count
    str wzr, [x9]
    mov w0, #E_OK
    ret
FUNC_END panel_null_init

FUNC_BEGIN panel_null_set_brightness
    cmp w0, #255
    mov w1, #255
    csel w0, w1, w0, hi
    ADR_ABS x9, g_panel_null_brightness
    str w0, [x9]
    ADR_ABS x9, g_panel_null_cmd_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    mov w0, #E_OK
    ret
FUNC_END panel_null_set_brightness

FUNC_BEGIN panel_null_blank
    ADR_ABS x9, g_panel_null_state
    mov w10, #1
    str w10, [x9]
    ADR_ABS x9, g_panel_null_cmd_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    mov w0, #E_OK
    ret
FUNC_END panel_null_blank

FUNC_BEGIN panel_null_unblank
    ADR_ABS x9, g_panel_null_state
    mov w10, #2
    str w10, [x9]
    ADR_ABS x9, g_panel_null_cmd_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    mov w0, #E_OK
    ret
FUNC_END panel_null_unblank

FUNC_BEGIN panel_null_sleep
    ADR_ABS x9, g_panel_null_state
    str wzr, [x9]
    ADR_ABS x9, g_panel_null_cmd_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    mov w0, #E_OK
    ret
FUNC_END panel_null_sleep

FUNC_BEGIN panel_null_wake
    ADR_ABS x9, g_panel_null_state
    mov w10, #2
    str w10, [x9]
    ADR_ABS x9, g_panel_null_cmd_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    mov w0, #E_OK
    ret
FUNC_END panel_null_wake

FUNC_BEGIN panel_null_get_power_state
    ADR_ABS x9, g_panel_null_state
    ldr w0, [x9]
    ret
FUNC_END panel_null_get_power_state

FUNC_BEGIN panel_null_set_power_state
    cmp w0, #2
    b.eq panel_null_wake
    cmp w0, #1
    b.eq panel_null_blank
    cmp w0, #0
    b.eq panel_null_sleep
    mov w0, #EINVAL
    ret
FUNC_END panel_null_set_power_state
