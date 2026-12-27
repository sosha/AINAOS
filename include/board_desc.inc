// include/board_desc.inc — Board descriptor struct published by platform/<board>/board.S.
// Every board-specific address, IRQ ID, memory window, and driver ops pointer
// flows to the portable kernel through g_board_desc.

.ifndef AINAOS_BOARD_DESC_INC
.equ AINAOS_BOARD_DESC_INC, 1

.equ BD_OFF_NAME_PTR_U64,        0x00
.equ BD_OFF_RAM_BASE_U64,        0x08
.equ BD_OFF_RAM_SIZE_U64,        0x10
.equ BD_OFF_BUDDY_BASE_U64,      0x18
.equ BD_OFF_BUDDY_SIZE_U64,      0x20
.equ BD_OFF_SHM_BASE_U64,        0x28
.equ BD_OFF_SHM_SIZE_U64,        0x30
.equ BD_OFF_BACKBUF_BASE_U64,    0x38
.equ BD_OFF_BACKBUF_SIZE_U64,    0x40
.equ BD_OFF_MODEL_ARENA_BASE_U64,0x48
.equ BD_OFF_MODEL_ARENA_SIZE_U64,0x50
.equ BD_OFF_GICD_BASE_U64,       0x58
.equ BD_OFF_GICC_BASE_U64,       0x60
.equ BD_OFF_UART_INTID_U32,      0x68
.equ BD_OFF_TIMER_PPI_U32,       0x6C
.equ BD_OFF_UART_OPS_U64,        0x70
.equ BD_OFF_TIMER_OPS_U64,       0x78
.equ BD_OFF_IRQ_OPS_U64,         0x80
.equ BD_OFF_I2C_OPS_U64,         0x88
.equ BD_OFF_TOUCH_OPS_U64,       0x90
.equ BD_OFF_FB_OPS_U64,          0x98
.equ BD_OFF_PANEL_OPS_U64,       0xA0
.equ BD_OFF_BLOCK_OPS_U64,       0xA8
.equ BD_OFF_POWER_OPS_U64,       0xB0
.equ BD_SIZE,                    0xB8

.endif
