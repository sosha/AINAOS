// lib/fmt.S — Pure zero-dependency number formatting helpers (AAPCS64).

.include "include/asm_macros.inc"

.section .text

// lib_fmt_u64(x0 = val, x1 = dst, x2 = cap) -> x0 = chars written (excl. NUL)
FUNC_BEGIN lib_fmt_u64
    cbz x2, 5f
    sub sp, sp, #32
    mov x3, #0                       // temp digit count
    mov x4, #10
    cbnz x0, 1f
    mov w5, #'0'
    strb w5, [sp]
    mov x3, #1
    b 2f
1:
    cbz x0, 2f
    udiv x6, x0, x4
    msub x7, x6, x4, x0
    add w7, w7, #'0'
    strb w7, [sp, x3]
    add x3, x3, #1
    mov x0, x6
    b 1b
2:
    sub x6, x2, #1                   // max payload chars
    mov x7, #0                       // out idx
3:
    cbz x3, 4f
    cmp x7, x6
    b.hs 4f
    sub x3, x3, #1
    ldrb w5, [sp, x3]
    strb w5, [x1, x7]
    add x7, x7, #1
    b 3b
4:
    strb wzr, [x1, x7]
    add sp, sp, #32
    mov x0, x7
    ret
5:
    mov x0, #0
    ret
FUNC_END lib_fmt_u64

// lib_fmt_hex(x0 = val, x1 = dst, x2 = cap, w3 = min_digits) -> x0 = chars written
FUNC_BEGIN lib_fmt_hex
    cbz x2, 6f
    sub sp, sp, #32
    mov x4, #0
1:
    and w5, w0, #0xF
    cmp w5, #9
    b.ls 2f
    add w5, w5, #('a' - 10)
    b 3f
2:
    add w5, w5, #'0'
3:
    strb w5, [sp, x4]
    add x4, x4, #1
    lsr x0, x0, #4
    cbnz x0, 1b
    cmp w4, w3
    b.lo 1b
4:
    sub x6, x2, #1
    mov x7, #0
5:
    cbz x4, 7f
    cmp x7, x6
    b.hs 7f
    sub x4, x4, #1
    ldrb w5, [sp, x4]
    strb w5, [x1, x7]
    add x7, x7, #1
    b 5b
7:
    strb wzr, [x1, x7]
    add sp, sp, #32
    mov x0, x7
    ret
6:
    mov x0, #0
    ret
FUNC_END lib_fmt_hex
