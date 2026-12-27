// platform/qemu/board.S — Publishes g_board_desc for QEMU virt (Phase 2).
// Pure data + validation helper: ZERO calls into gui/ or kernel/.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/board_desc.inc"
.include "platform/qemu/memmap.inc"

.section .rodata
.balign 4
qemu_board_name:
    .asciz "qemu-virt"

.section .data
.balign 8
.global g_board_desc
.type g_board_desc, @object
g_board_desc:
    .quad qemu_board_name          // BD_OFF_NAME_PTR_U64
    .quad BOARD_RAM_BASE_PA        // BD_OFF_RAM_BASE_U64
    .quad BOARD_RAM_SIZE           // BD_OFF_RAM_SIZE_U64
    .quad BOARD_BUDDY_BASE_PA      // BD_OFF_BUDDY_BASE_U64
    .quad BOARD_BUDDY_SIZE         // BD_OFF_BUDDY_SIZE_U64
    .quad BOARD_SHM_PA             // BD_OFF_SHM_BASE_U64
    .quad BOARD_SHM_SIZE           // BD_OFF_SHM_SIZE_U64
    .quad BOARD_BACKBUF_PA         // BD_OFF_BACKBUF_BASE_U64
    .quad BOARD_BACKBUF_SIZE       // BD_OFF_BACKBUF_SIZE_U64
    .quad BOARD_MODEL_ARENA_PA     // BD_OFF_MODEL_ARENA_BASE_U64
    .quad BOARD_MODEL_ARENA_SIZE   // BD_OFF_MODEL_ARENA_SIZE_U64
    .quad BOARD_GICD_PA            // BD_OFF_GICD_BASE_U64
    .quad BOARD_GICC_PA            // BD_OFF_GICC_BASE_U64
    .word BOARD_UART_INTID         // BD_OFF_UART_INTID_U32
    .word BOARD_TIMER_PPI          // BD_OFF_TIMER_PPI_U32
    .quad 0                        // BD_OFF_UART_OPS_U64 (bound in driver PR)
    .quad 0                        // BD_OFF_TIMER_OPS_U64
    .quad 0                        // BD_OFF_IRQ_OPS_U64
    .quad 0                        // BD_OFF_I2C_OPS_U64
    .quad 0                        // BD_OFF_TOUCH_OPS_U64
    .quad 0                        // BD_OFF_FB_OPS_U64
    .quad 0                        // BD_OFF_PANEL_OPS_U64
    .quad 0                        // BD_OFF_BLOCK_OPS_U64
    .quad 0                        // BD_OFF_POWER_OPS_U64
.size g_board_desc, BD_SIZE

.section .text

// board_validate_memmap() -> w0 = E_OK (0) or EINVAL (-22)
// Pure non-overlapping window check (replaces infinite park loop).
FUNC_BEGIN board_validate_memmap
    ADR_ABS x0, g_board_desc
    ldr x1, [x0, #BD_OFF_SHM_BASE_U64]
    ldr x2, [x0, #BD_OFF_SHM_SIZE_U64]
    ldr x3, [x0, #BD_OFF_BACKBUF_BASE_U64]
    ldr x4, [x0, #BD_OFF_BACKBUF_SIZE_U64]
    ldr x5, [x0, #BD_OFF_BUDDY_BASE_U64]
    add x6, x1, x2                   // shm_end
    cmp x6, x3
    b.hi 1f
    add x7, x3, x4                   // backbuf_end
    cmp x7, x5
    b.hi 1f
    mov w0, #E_OK
    ret
1:
    mov w0, #EINVAL
    ret
FUNC_END board_validate_memmap
