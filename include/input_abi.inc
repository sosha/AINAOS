// include/input_abi.inc — Normalized input event ABI (SPSC ring element).
// Fixed 32-byte record, naturally aligned.

.ifndef AINAOS_INPUT_ABI_INC
.equ AINAOS_INPUT_ABI_INC, 1

.equ INPUT_EV_NONE,        0
.equ INPUT_EV_TOUCH_DOWN,  1
.equ INPUT_EV_TOUCH_MOVE,  2
.equ INPUT_EV_TOUCH_UP,    3
.equ INPUT_EV_KEY_DOWN,    4
.equ INPUT_EV_KEY_UP,      5

.equ INPUT_KEY_POWER,      116
.equ INPUT_KEY_VOL_UP,     115
.equ INPUT_KEY_VOL_DOWN,   114

.equ EV_OFF_TYPE_U32,      0x00
.equ EV_OFF_CODE_U32,      0x04
.equ EV_OFF_X_I32,         0x08
.equ EV_OFF_Y_I32,         0x0C
.equ EV_OFF_PRESSURE_U32,  0x10
.equ EV_OFF_RESERVED_U32,  0x14
.equ EV_OFF_TS_MS_U64,     0x18
.equ EV_SIZE,              32

.endif
