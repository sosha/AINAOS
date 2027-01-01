// MT6795 touch_ops bridge for an RMI4 F12 record source.
//
// The board must bind a transport callback before boot. The callback fills an
// 8-byte F12 record and returns E_OK, or returns EAGAIN when no record is
// pending. Keeping transport separate from decoding lets boards use their
// actual I2C/IRQ wiring without inventing a DSI touch FIFO.

.include "include/asm_macros.inc"
.include "include/board_desc.inc"
.include "include/errno.inc"
.include "include/input_abi.inc"
.include "include/ops.inc"

.section .bss
.balign 8
g_mt6795_touch_read_fn: .zero 8
g_mt6795_touch_prev_down: .zero 4
g_mt6795_touch_initialized: .zero 4
g_mt6795_touch_record: .zero 8
g_mt6795_touch_event: .zero EV_SIZE

.section .data
.balign 8
.global g_mt6795_touch_ops
.type g_mt6795_touch_ops, @object
g_mt6795_touch_ops:
    .quad mt6795_touch_init
    .quad mt6795_touch_poll
.size g_mt6795_touch_ops, TOUCH_OPS_SIZE

.section .text
// mt6795_touch_bind_reader(x0 = callback(record8_ptr) -> E_OK/EAGAIN/error)
FUNC_BEGIN mt6795_touch_bind_reader
    ADR_ABS x9, g_mt6795_touch_read_fn
    str x0, [x9]
    ret
FUNC_END mt6795_touch_bind_reader

// mt6795_touch_init() -> E_OK only when the board published us and has a
// record source. Missing hardware is reported as ENODEV, not fake success.
FUNC_BEGIN mt6795_touch_init
    ADR_ABS x9, g_board_desc
    ldr x10, [x9, #BD_OFF_TOUCH_OPS_U64]
    ADR_ABS x11, g_mt6795_touch_ops
    cmp x10, x11
    b.ne 1f
    ADR_ABS x9, g_mt6795_touch_read_fn
    ldr x10, [x9]
    cbz x10, 1f
    ADR_ABS x9, g_mt6795_touch_prev_down
    str wzr, [x9]
    ADR_ABS x9, g_mt6795_touch_initialized
    mov w10, #1
    str w10, [x9]
    mov w0, #E_OK
    ret
1:
    mov w0, #ENODEV
    ret
FUNC_END mt6795_touch_init

// mt6795_touch_poll() -> E_OK when an event was queued, EAGAIN when idle,
// transport error otherwise.
FUNC_BEGIN mt6795_touch_poll
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    ADR_ABS x9, g_mt6795_touch_initialized
    ldr w10, [x9]
    cbz w10, touch_no_device
    ADR_ABS x9, g_mt6795_touch_read_fn
    ldr x19, [x9]
    cbz x19, touch_no_device
    ADR_ABS x0, g_mt6795_touch_record
    blr x19
    cbnz w0, touch_return

    ADR_ABS x0, g_mt6795_touch_record
    mov w1, #1440
    mov w2, #2560
    ADR_ABS x3, g_mt6795_touch_prev_down
    ADR_ABS x4, g_mt6795_touch_event
    mov x5, xzr
    bl rmi4_decode_f12_rec
    cbz w0, touch_idle
    ADR_ABS x0, g_mt6795_touch_event
    bl input_push_event
    b touch_return

touch_no_device:
    mov w0, #ENODEV
    b touch_return
touch_idle:
    mov w0, #EAGAIN
touch_return:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END mt6795_touch_poll

.end
