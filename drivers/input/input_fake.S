// drivers/input/input_fake.S — Fake touch_ops backend for QEMU testing.
// Pushes scripted input_event structs directly into kernel/input/input_core.S.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"
.include "include/input_abi.inc"

.section .bss
.balign 8
g_fake_ev:
    .zero EV_SIZE
BSS_U32 g_fake_pending

.section .data
.balign 8
.global g_input_fake_touch_ops
.type g_input_fake_touch_ops, @object
g_input_fake_touch_ops:
    .quad input_fake_init
    .quad input_fake_poll
.size g_input_fake_touch_ops, TOUCH_OPS_SIZE

.section .text

FUNC_BEGIN input_fake_init
    ADR_ABS x9, g_fake_pending
    str wzr, [x9]
    mov w0, #E_OK
    ret
FUNC_END input_fake_init

// input_fake_inject_tap(w0 = x, w1 = y) — stage one TOUCH_DOWN event
FUNC_BEGIN input_fake_inject_tap
    ADR_ABS x9, g_fake_ev
    mov w10, #INPUT_EV_TOUCH_DOWN
    str w10, [x9, #EV_OFF_TYPE_U32]
    str wzr, [x9, #EV_OFF_CODE_U32]
    str w0,  [x9, #EV_OFF_X_I32]
    str w1,  [x9, #EV_OFF_Y_I32]
    mov w10, #1
    str w10, [x9, #EV_OFF_PRESSURE_U32]
    str wzr, [x9, #EV_OFF_RESERVED_U32]
    str xzr, [x9, #EV_OFF_TS_MS_U64]
    ADR_ABS x9, g_fake_pending
    str w10, [x9]
    ret
FUNC_END input_fake_inject_tap

// input_fake_poll() -> w0 = E_OK if pushed, EAGAIN if idle
FUNC_BEGIN input_fake_poll
    ADR_ABS x9, g_fake_pending
    ldr w10, [x9]
    cbz w10, 1f
    str wzr, [x9]
    ADR_ABS x0, g_fake_ev
    b input_push_event
1:
    mov w0, #EAGAIN
    ret
FUNC_END input_fake_poll
