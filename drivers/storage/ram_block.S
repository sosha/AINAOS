// drivers/storage/ram_block.S — Portable RAM-backed block_ops driver.
// Replaces mmc_stub_qemu.S for clean unit tests, FS/GPT harnesses, and
// streaming GGUF loader tests against any in-memory disk image.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/ops.inc"

.equ RAMBLK_SECTOR_SIZE,  512

.section .bss
BSS_U64 g_ramblk_base
BSS_U64 g_ramblk_sectors

.section .data
.balign 8
.global g_ram_block_ops
.type g_ram_block_ops, @object
g_ram_block_ops:
    .quad ramblk_init
    .quad ramblk_read
    .quad ramblk_write
    .quad ramblk_flush
    .quad ramblk_sector_count
.size g_ram_block_ops, BLOCK_OPS_SIZE

.section .text

// ramblk_bind(x0 = base_ptr, x1 = total_bytes)
FUNC_BEGIN ramblk_bind
    ADR_ABS x9, g_ramblk_base
    str x0, [x9]
    lsr x1, x1, #9                   // total_bytes / 512
    ADR_ABS x9, g_ramblk_sectors
    str x1, [x9]
    ret
FUNC_END ramblk_bind

FUNC_BEGIN ramblk_init
    ADR_ABS x9, g_ramblk_base
    ldr x10, [x9]
    cbz x10, 1f
    mov w0, #E_OK
    ret
1:
    mov w0, #ENODEV
    ret
FUNC_END ramblk_init

// ramblk_read(x0 = lba, x1 = count, x2 = dst) -> w0 = E_OK / -errno
FUNC_BEGIN ramblk_read
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x6, x2                       // dst
    mov x7, x1                       // count
    ADR_ABS x9, g_ramblk_base
    ldr x3, [x9]
    cbz x3, 1f
    ADR_ABS x9, g_ramblk_sectors
    ldr x4, [x9]
    add x5, x0, x7
    cmp x5, x4
    b.hi 2f
    lsl x8, x0, #9                   // src offset
    add x1, x3, x8                   // src
    mov x0, x6                       // dst
    lsl x2, x7, #9                   // byte len
    bl lib_mem_copy
    mov w0, #E_OK
    b 3f
1:  mov w0, #ENODEV
    b 3f
2:  mov w0, #ERANGE
3:
    ldp x29, x30, [sp], #16
    ret
FUNC_END ramblk_read

FUNC_BEGIN ramblk_write
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x6, x2                       // src
    mov x7, x1                       // count
    ADR_ABS x9, g_ramblk_base
    ldr x3, [x9]
    cbz x3, 1f
    ADR_ABS x9, g_ramblk_sectors
    ldr x4, [x9]
    add x5, x0, x7
    cmp x5, x4
    b.hi 2f
    lsl x8, x0, #9
    add x0, x3, x8                   // dst
    mov x1, x6                       // src
    lsl x2, x7, #9                   // len
    bl lib_mem_copy
    mov w0, #E_OK
    b 3f
1:  mov w0, #ENODEV
    b 3f
2:  mov w0, #ERANGE
3:
    ldp x29, x30, [sp], #16
    ret
FUNC_END ramblk_write

FUNC_BEGIN ramblk_flush
    mov w0, #E_OK
    ret
FUNC_END ramblk_flush

FUNC_BEGIN ramblk_sector_count
    ADR_ABS x9, g_ramblk_sectors
    ldr x0, [x9]
    ret
FUNC_END ramblk_sector_count
