// include/ops.inc — Driver operations vtable offsets for portable kernel/drivers.
// All fields are 64-bit function pointers (NULL = unsupported / optional).

.ifndef AINAOS_OPS_INC
.equ AINAOS_OPS_INC, 1

// uart_ops
.equ UART_OPS_INIT,          0x00
.equ UART_OPS_PUTC,          0x08
.equ UART_OPS_GETC_NB,       0x10
.equ UART_OPS_RX_IRQ_ENABLE, 0x18
.equ UART_OPS_SIZE,          32

// timer_ops
.equ TIMER_OPS_INIT,         0x00
.equ TIMER_OPS_NOW_NS,       0x08
.equ TIMER_OPS_NOW_MS,       0x10
.equ TIMER_OPS_REARM,        0x18
.equ TIMER_OPS_SIZE,         32

// irq_ops
.equ IRQ_OPS_INIT,           0x00
.equ IRQ_OPS_ENABLE,         0x08
.equ IRQ_OPS_DISABLE,        0x10
.equ IRQ_OPS_ACK,            0x18
.equ IRQ_OPS_EOI,            0x20
.equ IRQ_OPS_SIZE,           40

// i2c_ops
.equ I2C_OPS_INIT,           0x00
.equ I2C_OPS_WRITE,          0x08
.equ I2C_OPS_READ,           0x10
.equ I2C_OPS_WR_RD,          0x18
.equ I2C_OPS_SIZE,           32

// touch_ops
.equ TOUCH_OPS_INIT,         0x00
.equ TOUCH_OPS_POLL,         0x08
.equ TOUCH_OPS_SIZE,         16

// fb_ops
.equ FB_OPS_INIT,            0x00
.equ FB_OPS_GET_INFO,        0x08
.equ FB_OPS_FLUSH,           0x10
.equ FB_OPS_SIZE,            24

// panel_ops (DSI AMOLED / PWM LCD / null)
.equ PANEL_OPS_INIT,           0x00
.equ PANEL_OPS_SET_BRIGHTNESS, 0x08
.equ PANEL_OPS_BLANK,          0x10
.equ PANEL_OPS_UNBLANK,        0x18
.equ PANEL_OPS_SLEEP,          0x20
.equ PANEL_OPS_WAKE,           0x28
.equ PANEL_OPS_GET_POWER_STATE, 0x30
.equ PANEL_OPS_SET_POWER_STATE, 0x38
.equ PANEL_OPS_SIZE,           64

// block_ops (eMMC / RAM disk / future UFS/NVMe)
.equ BLOCK_OPS_INIT,         0x00
.equ BLOCK_OPS_READ,         0x08
.equ BLOCK_OPS_WRITE,        0x10
.equ BLOCK_OPS_FLUSH,        0x18
.equ BLOCK_OPS_SECTOR_COUNT, 0x20
.equ BLOCK_OPS_SIZE,         40

// power_ops (PSCI + platform PMIC/WDT fallback)
.equ POWER_OPS_POWEROFF,     0x00
.equ POWER_OPS_REBOOT,       0x08
.equ POWER_OPS_BATTERY_MV,   0x10
.equ POWER_OPS_BATTERY_PCT,  0x18
.equ POWER_OPS_SIZE,         32

.endif
