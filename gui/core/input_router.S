// gui/core/input_router.S — Single consumer draining kernel/input/input_core.S.
// Routes touch events to active windowed EL0 app (if set) or āinaUI screen_mgr.
// Routes key events to active screen_mgr first, then optional system key handler.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/input_abi.inc"

.section .bss
.balign 8
g_router_ev_buf:
    .zero EV_SIZE
BSS_U64 g_router_win_fn              // optional fn(ev_ptr) -> w0 = handled (0/1)
BSS_U64 g_router_syskey_fn           // optional fn(keycode_u32) -> w0 = handled (0/1)

.section .text

// ainaui_input_router_init(x0 = win_cb_or_0, x1 = syskey_cb_or_0)
FUNC_BEGIN ainaui_input_router_init
    ADR_ABS x9, g_router_win_fn
    str x0, [x9]
    ADR_ABS x9, g_router_syskey_fn
    str x1, [x9]
    ret
FUNC_END ainaui_input_router_init

// ainaui_input_pump(w0 = max_events) -> w0 = events processed
FUNC_BEGIN ainaui_input_pump
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0                      // max_events
    mov w20, #0                      // processed

pump_loop:
    cmp w20, w19
    b.hs pump_done
    ADR_ABS x0, g_router_ev_buf
    bl input_pop_event
    cbnz w0, pump_done               // empty or ENODEV

    // Give active windowed EL0 app first chance at the event
    ADR_ABS x9, g_router_win_fn
    ldr x10, [x9]
    cbz x10, pump_dispatch
    ADR_ABS x0, g_router_ev_buf
    blr x10
    cbnz w0, pump_next               // consumed by window

pump_dispatch:
    ADR_ABS x9, g_router_ev_buf
    ldr w10, [x9, #EV_OFF_TYPE_U32]
    cmp w10, #INPUT_EV_TOUCH_DOWN
    b.eq pump_touch
    cmp w10, #INPUT_EV_KEY_DOWN
    b.eq pump_key
    b pump_next

pump_touch:
    ldr w0, [x9, #EV_OFF_X_I32]
    ldr w1, [x9, #EV_OFF_Y_I32]
    bl ainaui_screen_tap
    b pump_next

pump_key:
    ldr w0, [x9, #EV_OFF_CODE_U32]
    ADR_ABS x9, g_router_syskey_fn
    ldr x10, [x9]
    cbz x10, pump_next
    blr x10

pump_next:
    add w20, w20, #1
    b pump_loop

pump_done:
    mov w0, w20
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_input_pump
