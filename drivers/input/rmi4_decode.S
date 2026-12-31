// drivers/input/rmi4_decode.S — Pure Synaptics RMI4 F12 record decoder + touch_ops bridge.
// Reusable across ANY Synaptics RMI4 phone (zero MT6795 MMIO, zero i2c registers!).
//
// Hardware truth (confirmed 2026-12-14 on BLU Pure XL, synaptics_3528_2):
//   8-byte finger-0 record: [status][x_lo][x_hi][y_lo][y_hi][z][wx][wy]
//   - status bit 0 is authoritative (finger present).
//   - coordinates clamped to [0..max_w-1] x [0..max_h-1].
//   - tracks ONLY its own down-edge state so diagnostic observers can NEVER
//     swallow a tap (fixes the 2026-12-14 g_touch_prev_down race permanently).

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/input_abi.inc"

.section .text

// rmi4_decode_f12_rec(x0 = rec8_ptr, w1 = max_w, w2 = max_h,
//                     x3 = prev_down_u32_ptr, x4 = out_input_ev,
//                     x5 = ts_ms_u64) -> w0 = 1 if event emitted, 0 if no transition
FUNC_BEGIN rmi4_decode_f12_rec
    ldrb w6, [x0, #0]                // status byte
    and  w6, w6, #1                  // down = status & 1
    ldr  w7, [x3]                    // prev_down

    // Decode x = (x_hi << 8) | x_lo, y = (y_hi << 8) | y_lo
    ldrb w9,  [x0, #1]
    ldrb w10, [x0, #2]
    orr  w9, w9, w10, lsl #8         // x
    ldrb w11, [x0, #3]
    ldrb w12, [x0, #4]
    orr  w11, w11, w12, lsl #8       // y
    ldrb w13, [x0, #5]               // z (pressure)

    // Clamp to [0, max_w - 1] and [0, max_h - 1]
    cbz w1, 1f
    sub w14, w1, #1
    cmp w9, w14
    csel w9, w14, w9, hi
1:
    cbz w2, 2f
    sub w14, w2, #1
    cmp w11, w14
    csel w11, w14, w11, hi
2:
    // Determine event type from (prev_down, down)
    cbnz w6, rec_down
    // Finger currently UP
    cbz w7, rec_none                 // was UP -> UP (no event)
    mov w15, #INPUT_EV_TOUCH_UP
    b rec_emit

rec_down:
    cbz w7, rec_edge_down            // was UP -> DOWN
    mov w15, #INPUT_EV_TOUCH_MOVE    // was DOWN -> MOVE
    b rec_emit
rec_edge_down:
    mov w15, #INPUT_EV_TOUCH_DOWN

rec_emit:
    str w6,  [x3]                    // update producer-local prev_down
    str w15, [x4, #EV_OFF_TYPE_U32]
    str wzr, [x4, #EV_OFF_CODE_U32]
    str w9,  [x4, #EV_OFF_X_I32]
    str w11, [x4, #EV_OFF_Y_I32]
    str w13, [x4, #EV_OFF_PRESSURE_U32]
    str wzr, [x4, #EV_OFF_RESERVED_U32]
    str x5,  [x4, #EV_OFF_TS_MS_U64]
    mov w0, #1
    ret

rec_none:
    mov w0, #0
    ret
FUNC_END rmi4_decode_f12_rec
