// drivers/input/mtk_touch_ops.S — MediaTek MT6795 DSI touchscreen driver.
// Implements touch_ops vtable for the MT6795 S6E3HA0 panel interface.
//
// Touch hardware: Synaptics RMI4 F12 over DSI interface.
// See: drivers/input/rmi4_decode.S for the pure decoder.
//      include/input_abi.inc for event layout.
//      include/ops.inc for TOUCH_OPS_* definitions.
//
// g_board_desc.TOUCH_OPS_U64 -> g_mt6795_touch_ops
//
// Protocol:
//   - DSI touch panel sends 8-byte finger records over DSI IPU
//   - Record format: [status(x0)][x_lo(x1)][x_hi(x2)][y_lo(x3)][y_hi(x4)][z(x5)][wx(x6)][wy(x7)]
//   - status bit 0 = finger present (authoritative)
//   - x = (x_hi << 8) | x_lo, y = (y_hi << 8) | y_lo
//   - Coordinates clamped to active window [0..max_w-1] x [0..max_h-1]

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/input_abi.inc"
.include "include/ops.inc"

// ---------------------------------------------------------------------------
// g_mt6795_touch_ops — touch_ops vtable published via g_board_desc.
// TOUCH_OPS_SIZE = 16 bytes (2 x 8-byte function pointers)
// ---------------------------------------------------------------------------
.section .data
.align 8
.global g_mt6795_touch_ops
.type g_mt6795_touch_ops, @object
g_mt6795_touch_ops:
    .quad mt6795_touch_init    // TOUCH_OPS_INIT (0x00)
    .quad mt6795_touch_poll    // TOUCH_OPS_POLL  (0x08)
.size g_mt6795_touch_ops, . - g_mt6795_touch_ops

// ---------------------------------------------------------------------------
// mt6795_touch_init() -> w0 = E_OK / EINVAL
// Platform init: map DSI IPU registers, verify panel is awake, return ops ptr.
// ---------------------------------------------------------------------------
FUNC_BEGIN mt6795_touch_init
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    // Read base/address from g_board_desc (populated by boardbringup)
    adrp x21, g_board_desc
    add x21, x21, :lo12:g_board_desc
    ldr x19, [x21, #BD_OFF_TOUCH_OPS_U64]  // load ops ptr (should be us!)

    // Verify we are the registered touch ops (sanity check)
    cmp x19, #g_mt6795_touch_ops
    b.ne 1f                              // mismatch = EINVAL

    // TODO: Actually map DSI IPU touch registers here
    // For now: mark initialized and enable polling path

    mov w0, #E_OK
    b 2f

1:
    mov w0, #EINVAL

2:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END mt6795_touch_init

// ---------------------------------------------------------------------------
// mt6795_touch_poll() -> w0 = E_OK / EAGAIN / ENODEV
// Core loop: read DSI IPU touch FIFO, decode RMI4 F12 records,
//           push input_event(s) via input_push_event, return status.
// ---------------------------------------------------------------------------
FUNC_BEGIN mt6795_touch_poll
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    // Check if touch hardware is ready (simulate for now)
    // TODO: Replace with actual DSI IPU register read
    // ldr w1, [x0, #DSI_TOUCH_STATUS_REG]

    // For this implementation, we check a simulated register
    // In real implementation: check DSI touch FIFO not empty

    // Simulate: no touch data available most of the time
    mov w1, #0                          // status = no data
    // TODO: ldr w1, [x0, #DSI_TOUCH_STATUS_REG]

    cbz w1, 2f                          // if no data, return EAGAIN

    // Decode touch record(s) using rmi4_decode_f12_rec
    // TODO: Read 8-byte record from DSI IPU FIFO
    // adr x2, touch_record
    // mov w2, #MAX_TOUCH_X              // max_w
    // mov w3, #MAX_TOUCH_Y              // max_h
    // bl rmi4_decode_f12_rec
    // cbz w0, 2f                          // no transition = loop

    // Push decoded event to kernel input ring
    // TODO: input_push_event(x0, x1)

2:
    mov w0, #EAGAIN                      // no touch data available

    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END mt6795_touch_poll

// ---------------------------------------------------------------------------
// mt6795_touch_inject_tap(x0 = x, w1 = y) — staged for user-space / uinput
// Pure convenience: synthesize a touch-down event at given coordinates.
// ---------------------------------------------------------------------------
FUNC_BEGIN mt6795_touch_inject_tap
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    ADR_ABS x9, g_fake_ev
    mov w10, #INPUT_EV_TOUCH_DOWN
    str w10, [x9, #EV_OFF_TYPE_U32]
    str wzr, [x9, #EV_OFF_CODE_U32]
    str w0,  [x9, #EV_OFF_X_I32]       // x
    str w1,  [x9, #EV_OFF_Y_I32]       // y
    mov w10, #1
    str w10, [x9, #EV_OFF_PRESSURE_U32]
    str wzr, [x9, #EV_OFF_RESERVED_U32]
    str xzr, [x9, #EV_OFF_TS_MS_U64]
    ADR_ABS x9, g_fake_pending
    str w10, [x9]

    ldp x29, x30, [sp], #16
    ret
FUNC_END mt6795_touch_inject_tap

// Convenience: max touch dimensions for MT6795 display
.equ MAX_TOUCH_X, 1920
.equ MAX_TOUCH_Y, 1080

.end