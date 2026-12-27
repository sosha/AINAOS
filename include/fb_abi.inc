// include/fb_abi.inc — Framebuffer & window rectangle ABI (width-explicit).

.ifndef AINAOS_FB_ABI_INC
.equ AINAOS_FB_ABI_INC, 1

.equ FB_FMT_RGBA8888,      0
.equ FB_FMT_BGRA8888,      1
.equ FB_FMT_RGBX8888,      2

.equ FB_OFF_ADDR_U64,      0x00
.equ FB_OFF_WIDTH_U32,     0x08
.equ FB_OFF_HEIGHT_U32,    0x0C
.equ FB_OFF_STRIDE_U32,    0x10
.equ FB_OFF_FMT_U32,       0x14
.equ FB_INFO_SIZE,         24

.equ RECT_OFF_X_I32,       0x00
.equ RECT_OFF_Y_I32,       0x04
.equ RECT_OFF_W_I32,       0x08
.equ RECT_OFF_H_I32,       0x0C
.equ RECT_SIZE,            16

.endif
