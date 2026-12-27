// lib/mem.S — Pure zero-dependency memory helpers (AAPCS64).

.include "include/asm_macros.inc"

.section .text

// lib_mem_copy(x0 = dst, x1 = src, x2 = n) -> x0 = dst
FUNC_BEGIN lib_mem_copy
    mov x3, x0
    // Fast 8-byte path when dst and src share 8-byte alignment
    orr x4, x0, x1
    tst x4, #7
    b.ne 2f
1:
    cmp x2, #8
    b.lo 2f
    ldr x5, [x1], #8
    str x5, [x3], #8
    sub x2, x2, #8
    b 1b
2:
    cbz x2, 3f
    ldrb w5, [x1], #1
    strb w5, [x3], #1
    sub x2, x2, #1
    b 2b
3:
    ret
FUNC_END lib_mem_copy

// lib_mem_set(x0 = dst, w1 = byte, x2 = n) -> x0 = dst
FUNC_BEGIN lib_mem_set
    mov x3, x0
    and w4, w1, #0xFF
    tst x3, #7
    b.ne 2f
    // Broadcast byte into 64-bit pattern
    orr w5, w4, w4, lsl #8
    orr w5, w5, w5, lsl #16
    orr x5, x5, x5, lsl #32
1:
    cmp x2, #8
    b.lo 2f
    str x5, [x3], #8
    sub x2, x2, #8
    b 1b
2:
    cbz x2, 3f
    strb w4, [x3], #1
    sub x2, x2, #1
    b 2b
3:
    ret
FUNC_END lib_mem_set

// lib_mem_move(x0 = dst, x1 = src, x2 = n) -> x0 = dst (overlap-safe)
FUNC_BEGIN lib_mem_move
    cmp x0, x1
    b.ls 1f
    add x3, x1, x2
    cmp x0, x3
    b.hs 1f
    // Backward copy
    add x3, x0, x2
    add x4, x1, x2
2:
    cbz x2, 3f
    ldrb w5, [x4, #-1]!
    strb w5, [x3, #-1]!
    sub x2, x2, #1
    b 2b
3:
    ret
1:
    b lib_mem_copy
FUNC_END lib_mem_move

// lib_mem_cmp(x0 = a, x1 = b, x2 = n) -> w0 = a[i] - b[i] (0 if equal)
FUNC_BEGIN lib_mem_cmp
1:
    cbz x2, 2f
    ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    cmp w3, w4
    b.ne 3f
    sub x2, x2, #1
    b 1b
2:
    mov w0, #0
    ret
3:
    sub w0, w3, w4
    ret
FUNC_END lib_mem_cmp
