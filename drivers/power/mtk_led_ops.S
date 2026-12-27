// drivers/power/mtk_led_ops.S — Clean LED/vibrator adapter (#350).
// Decouples notification/heartbeat feedback from PMIC MMIO internals.

.include "include/asm_macros.inc"
.include "include/errno.inc"

.section .bss
BSS_U64 g_led_set_fn
BSS_U64 g_vib_set_fn

.section .text

// led_ops_bind(x0 = led_set_fn, x1 = vib_set_fn)
FUNC_BEGIN led_ops_bind
    ADR_ABS x9, g_led_set_fn
    str x0, [x9]
    ADR_ABS x9, g_vib_set_fn
    str x1, [x9]
    ret
FUNC_END led_ops_bind

// led_ops_set(w0 = on_0_or_1) -> w0 = E_OK / ENODEV
FUNC_BEGIN led_ops_set
    ADR_ABS x9, g_led_set_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov w0, #ENODEV
    ret
FUNC_END led_ops_set

// vib_ops_set(w0 = on_0_or_1) -> w0 = E_OK / ENODEV
FUNC_BEGIN vib_ops_set
    ADR_ABS x9, g_vib_set_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov w0, #ENODEV
    ret
FUNC_END vib_ops_set
