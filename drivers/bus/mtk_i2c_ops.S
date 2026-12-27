// drivers/bus/mtk_i2c_ops.S — Clean i2c_ops adapter with parameterized base.
// Decouples bus transactions from touch controllers (drivers/input/rmi4_decode.S)
// so any Synaptics RMI4 device can reuse the exact same decoder over any I2C bus.
//
// Consumes pluggable low-level transfer callbacks (bound by platform/<board>/board.S)
// or returns ENODEV safely when unbound. Zero touch logic, zero PLATFORM_* #ifdefs.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.section .bss
BSS_U64 g_i2c_hw_init_fn
BSS_U64 g_i2c_hw_wr_fn
BSS_U64 g_i2c_hw_rd_fn
BSS_U64 g_i2c_hw_wrrd_fn

.section .data
.balign 8
.global g_mtk_i2c_ops
.type g_mtk_i2c_ops, @object
g_mtk_i2c_ops:
    .quad mtk_i2c_op_init
    .quad mtk_i2c_op_write
    .quad mtk_i2c_op_read
    .quad mtk_i2c_op_wr_rd
.size g_mtk_i2c_ops, I2C_OPS_SIZE

.section .text

// mtk_i2c_bind(x0 = init_fn, x1 = wr_fn, x2 = rd_fn, x3 = wrrd_fn)
FUNC_BEGIN mtk_i2c_bind
    ADR_ABS x9, g_i2c_hw_init_fn
    str x0, [x9]
    ADR_ABS x9, g_i2c_hw_wr_fn
    str x1, [x9]
    ADR_ABS x9, g_i2c_hw_rd_fn
    str x2, [x9]
    ADR_ABS x9, g_i2c_hw_wrrd_fn
    str x3, [x9]
    ret
FUNC_END mtk_i2c_bind

FUNC_BEGIN mtk_i2c_op_init
    ADR_ABS x9, g_i2c_hw_init_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov w0, #ENODEV
    ret
FUNC_END mtk_i2c_op_init

FUNC_BEGIN mtk_i2c_op_write
    ADR_ABS x9, g_i2c_hw_wr_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov w0, #ENODEV
    ret
FUNC_END mtk_i2c_op_write

FUNC_BEGIN mtk_i2c_op_read
    ADR_ABS x9, g_i2c_hw_rd_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov w0, #ENODEV
    ret
FUNC_END mtk_i2c_op_read

FUNC_BEGIN mtk_i2c_op_wr_rd
    ADR_ABS x9, g_i2c_hw_wrrd_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov w0, #ENODEV
    ret
FUNC_END mtk_i2c_op_wr_rd
