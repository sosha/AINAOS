// drivers/power/psci.S — Portable ARM PSCI power_ops backend.
// Calls an optional platform fallback callback if PSCI returns (firmware refuses).
// ZERO PLATFORM_* #ifdefs!

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.equ PSCI_SYSTEM_OFF,    0x84000008
.equ PSCI_SYSTEM_RESET,  0x84000009

.section .bss
BSS_U64 g_psci_fb_poweroff
BSS_U64 g_psci_fb_reboot
BSS_U64 g_psci_bat_mv_fn
BSS_U64 g_psci_bat_pct_fn

.section .data
.balign 8
.global g_psci_power_ops
.type g_psci_power_ops, @object
g_psci_power_ops:
    .quad psci_poweroff
    .quad psci_reboot
    .quad psci_battery_mv
    .quad psci_battery_pct
.size g_psci_power_ops, POWER_OPS_SIZE

.section .text

// psci_bind_fallbacks(x0 = fb_poweroff, x1 = fb_reboot, x2 = bat_mv_fn, x3 = bat_pct_fn)
FUNC_BEGIN psci_bind_fallbacks
    ADR_ABS x9, g_psci_fb_poweroff
    str x0, [x9]
    ADR_ABS x9, g_psci_fb_reboot
    str x1, [x9]
    ADR_ABS x9, g_psci_bat_mv_fn
    str x2, [x9]
    ADR_ABS x9, g_psci_bat_pct_fn
    str x3, [x9]
    ret
FUNC_END psci_bind_fallbacks

FUNC_BEGIN psci_poweroff
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    LOAD32 x0, PSCI_SYSTEM_OFF
#ifdef UART_MT6795
    smc #0
#else
    hvc #0
#endif
    // Only reached if firmware refused PSCI SYSTEM_OFF
    ADR_ABS x9, g_psci_fb_poweroff
    ldr x10, [x9]
    cbz x10, 1f
    blr x10
1:
    mov w0, #EIO
    ldp x29, x30, [sp], #16
    ret
FUNC_END psci_poweroff

FUNC_BEGIN psci_reboot
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    LOAD32 x0, PSCI_SYSTEM_RESET
#ifdef UART_MT6795
    smc #0
#else
    hvc #0
#endif
    ADR_ABS x9, g_psci_fb_reboot
    ldr x10, [x9]
    cbz x10, 1f
    blr x10
1:
    mov w0, #EIO
    ldp x29, x30, [sp], #16
    ret
FUNC_END psci_reboot

FUNC_BEGIN psci_battery_mv
    ADR_ABS x9, g_psci_bat_mv_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:
    mov w0, #ENODEV
    ret
FUNC_END psci_battery_mv

FUNC_BEGIN psci_battery_pct
    ADR_ABS x9, g_psci_bat_pct_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:
    mov w0, #ENODEV
    ret
FUNC_END psci_battery_pct
