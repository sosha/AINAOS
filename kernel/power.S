// kernel/power.S — Portable ordered shutdown & reboot coordinator (Milestone 7).
// Sequence:
//   1. Flush registered storage/log hook (expdb + dirty AINA-FS metadata)
//   2. Sleep/blank panel via panel_ops->sleep() (if registered)
//   3. Stop/park secondary CPUs hook (if registered)
//   4. Invoke power_ops->poweroff() or power_ops->reboot() (PSCI -> platform fallback)

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.equ SHUTDOWN_POWEROFF,  0
.equ SHUTDOWN_REBOOT,    1

.section .bss
BSS_U64 g_pwr_flush_cb
BSS_U64 g_pwr_panel_ops
BSS_U64 g_pwr_park_cpus_cb
BSS_U64 g_pwr_ops

.section .text

// power_init(x0 = flush_cb, x1 = panel_ops, x2 = park_cpus_cb, x3 = power_ops)
FUNC_BEGIN power_init
    ADR_ABS x9, g_pwr_flush_cb
    str x0, [x9]
    ADR_ABS x9, g_pwr_panel_ops
    str x1, [x9]
    ADR_ABS x9, g_pwr_park_cpus_cb
    str x2, [x9]
    ADR_ABS x9, g_pwr_ops
    str x3, [x9]
    ret
FUNC_END power_init

// sys_shutdown(w0 = SHUTDOWN_POWEROFF | SHUTDOWN_REBOOT) -> w0 = -errno only if power_ops returns
FUNC_BEGIN sys_shutdown
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0

    // 1. Flush logs / filesystem
    ADR_ABS x9, g_pwr_flush_cb
    ldr x10, [x9]
    cbz x10, 1f
    blr x10
1:
    // 2. Sleep panel via panel_ops->sleep()
    ADR_ABS x9, g_pwr_panel_ops
    ldr x10, [x9]
    cbz x10, 2f
    ldr x11, [x10, #PANEL_OPS_SLEEP]
    cbz x11, 2f
    blr x11
2:
    // 3. Park secondary CPUs
    ADR_ABS x9, g_pwr_park_cpus_cb
    ldr x10, [x9]
    cbz x10, 3f
    blr x10
3:
    // 4. Invoke power_ops->poweroff() or reboot()
    ADR_ABS x9, g_pwr_ops
    ldr x10, [x9]
    cbz x10, 4f
    cmp w19, #SHUTDOWN_REBOOT
    b.eq 5f
    ldr x11, [x10, #POWER_OPS_POWEROFF]
    cbz x11, 4f
    blr x11
    b 6f
5:
    ldr x11, [x10, #POWER_OPS_REBOOT]
    cbz x11, 4f
    blr x11
6:
    mov w0, #EIO                     // power_ops unexpectedly returned
    b 7f
4:
    mov w0, #ENODEV
7:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END sys_shutdown
