// drivers/storage/mtk_msdc_ops.S — Clean block_ops adapter for MTK MSDC eMMC (#349).
// Zero inline MMC_SELFTEST #ifdefs! Platform binds verified HW callbacks or
// leaves unbound (safely returning ENODEV).

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.section .bss
BSS_U64 g_msdc_init_fn
BSS_U64 g_msdc_read_fn
BSS_U64 g_msdc_write_fn
BSS_U64 g_msdc_flush_fn
BSS_U64 g_msdc_sectors_fn

.section .data
.balign 8
.global g_mtk_msdc_block_ops
.type g_mtk_msdc_block_ops, @object
g_mtk_msdc_block_ops:
    .quad mtk_msdc_op_init
    .quad mtk_msdc_op_read
    .quad mtk_msdc_op_write
    .quad mtk_msdc_op_flush
    .quad mtk_msdc_op_sector_count
.size g_mtk_msdc_block_ops, BLOCK_OPS_SIZE

.section .text

// mtk_msdc_bind(x0=init, x1=read, x2=write, x3=flush, x4=sector_count)
FUNC_BEGIN mtk_msdc_bind
    ADR_ABS x9, g_msdc_init_fn
    str x0, [x9]
    ADR_ABS x9, g_msdc_read_fn
    str x1, [x9]
    ADR_ABS x9, g_msdc_write_fn
    str x2, [x9]
    ADR_ABS x9, g_msdc_flush_fn
    str x3, [x9]
    ADR_ABS x9, g_msdc_sectors_fn
    str x4, [x9]
    ret
FUNC_END mtk_msdc_bind

FUNC_BEGIN mtk_msdc_op_init
    ADR_ABS x9, g_msdc_init_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov w0, #ENODEV
    ret
FUNC_END mtk_msdc_op_init

FUNC_BEGIN mtk_msdc_op_read
    ADR_ABS x9, g_msdc_read_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov w0, #ENODEV
    ret
FUNC_END mtk_msdc_op_read

FUNC_BEGIN mtk_msdc_op_write
    ADR_ABS x9, g_msdc_write_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov w0, #ENODEV
    ret
FUNC_END mtk_msdc_op_write

FUNC_BEGIN mtk_msdc_op_flush
    ADR_ABS x9, g_msdc_flush_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov w0, #ENODEV
    ret
FUNC_END mtk_msdc_op_flush

FUNC_BEGIN mtk_msdc_op_sector_count
    ADR_ABS x9, g_msdc_sectors_fn
    ldr x10, [x9]
    cbz x10, 1f
    br x10
1:  mov x0, #0
    ret
FUNC_END mtk_msdc_op_sector_count
