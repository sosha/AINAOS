// kernel/input/input_core.S — Single-producer / single-consumer input event queue.
// Built on lib/ring.S + include/input_abi.inc.
//
// Eliminates the shared g_touch_prev_down bug class permanently:
//   - Producers (drivers/input/rmi4_touch.S, mtk_kpd.S, input_fake.S) call
//     input_push_event(ev_ptr).
//   - Optional diagnostic observer receives a READ-ONLY copy (cannot consume or
//     swallow events!).
//   - Single consumer (gui/core/input_router.S) calls input_pop_event(out_ptr).

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/input_abi.inc"

.equ INPUT_RING_CAP,     64              // power of two
.equ INPUT_RING_BYTES,   (24 + INPUT_RING_CAP * EV_SIZE)

.section .bss
.balign 8
g_input_ring:
    .zero INPUT_RING_BYTES
BSS_U64 g_input_observer_fn              // optional fn(const struct input_event *)
BSS_U32 g_input_ready

.section .text

// input_core_init() -> w0 = E_OK / EINVAL
FUNC_BEGIN input_core_init
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADR_ABS x0, g_input_ring
    mov w1, #INPUT_RING_CAP
    mov w2, #EV_SIZE
    bl lib_ring_init
    cbnz w0, 1f
    ADR_ABS x9, g_input_observer_fn
    str xzr, [x9]
    ADR_ABS x9, g_input_ready
    mov w10, #1
    str w10, [x9]
    mov w0, #E_OK
1:
    ldp x29, x30, [sp], #16
    ret
FUNC_END input_core_init

// input_set_observer(x0 = fn_ptr_or_null) — read-only diagnostic hook
FUNC_BEGIN input_set_observer
    ADR_ABS x9, g_input_observer_fn
    str x0, [x9]
    ret
FUNC_END input_set_observer

// input_push_event(x0 = const struct input_event *) -> w0 = E_OK / EAGAIN / ENODEV
FUNC_BEGIN input_push_event
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0

    ADR_ABS x9, g_input_ready
    ldr w10, [x9]
    cbz w10, 2f

    // Push into ring FIRST so observer can never block or swallow the event.
    ADR_ABS x0, g_input_ring
    mov x1, x19
    bl lib_ring_push
    mov w20, w0

    // Optional read-only observer receives pointer to caller's struct.
    ADR_ABS x9, g_input_observer_fn
    ldr x10, [x9]
    cbz x10, 1f
    mov x0, x19
    blr x10
1:
    mov w0, w20
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
2:
    mov w0, #ENODEV
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END input_push_event

// input_pop_event(x0 = struct input_event *out) -> w0 = E_OK / EAGAIN / ENODEV
FUNC_BEGIN input_pop_event
    ADR_ABS x9, g_input_ready
    ldr w10, [x9]
    cbz w10, 1f
    mov x1, x0
    ADR_ABS x0, g_input_ring
    b lib_ring_pop
1:
    mov w0, #ENODEV
    ret
FUNC_END input_pop_event

// input_drop_count() -> w0 = number of dropped events since init
FUNC_BEGIN input_drop_count
    ADR_ABS x9, g_input_ring
    ldr w0, [x9, #0x10]              // RING_DROPS_U32
    ret
FUNC_END input_drop_count
