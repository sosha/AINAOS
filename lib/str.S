// lib/str.S — Pure zero-dependency string helpers (AAPCS64).
// Usable in kernel, āinaUI, EL0 services, and future production ports.

.include "include/asm_macros.inc"
.include "include/errno.inc"

.section .text

// lib_str_len(x0 = cstr) -> x0 = length (excluding NUL)
FUNC_BEGIN lib_str_len
    mov x1, x0
1:
    ldrb w2, [x1], #1
    cbnz w2, 1b
    sub x0, x1, x0
    sub x0, x0, #1
    ret
FUNC_END lib_str_len

// lib_str_cmp(x0 = a, x1 = b) -> w0 = a[i] - b[i] (0 if equal)
FUNC_BEGIN lib_str_cmp
1:
    ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov w0, #0
    ret
2:
    sub w0, w2, w3
    ret
FUNC_END lib_str_cmp

// lib_str_eq(x0 = a, x1 = b) -> w0 = 1 if equal else 0
FUNC_BEGIN lib_str_eq
1:
    ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov w0, #1
    ret
2:
    mov w0, #0
    ret
FUNC_END lib_str_eq

// lib_str_copy(x0 = dst, x1 = src, x2 = cap) -> x0 = bytes copied (excl. NUL)
// Always NUL-terminates if cap > 0.
FUNC_BEGIN lib_str_copy
    cbz x2, 3f
    sub x3, x2, #1
    mov x4, #0
1:
    cmp x4, x3
    b.hs 2f
    ldrb w5, [x1, x4]
    strb w5, [x0, x4]
    cbz w5, 4f
    add x4, x4, #1
    b 1b
2:
    strb wzr, [x0, x4]
4:
    mov x0, x4
    ret
3:
    mov x0, #0
    ret
FUNC_END lib_str_copy

// lib_parse_u32(x0 = cstr, x1 = out_u32_ptr) -> w0 = E_OK (0) or EINVAL (-22)
FUNC_BEGIN lib_parse_u32
    ldrb w2, [x0]
    cbz w2, 3f
    mov w3, #0
    mov w4, #10
1:
    ldrb w2, [x0], #1
    cbz w2, 2f
    sub w5, w2, #'0'
    cmp w5, #9
    b.hi 3f
    umull x6, w3, w4
    add x6, x6, w5, uxtw
    lsr x7, x6, #32
    cbnz x7, 3f
    mov w3, w6
    b 1b
2:
    str w3, [x1]
    mov w0, #E_OK
    ret
3:
    mov w0, #EINVAL
    ret
FUNC_END lib_parse_u32

// lib_parse_hex(x0 = cstr, x1 = out_u64_ptr) -> w0 = E_OK (0) or EINVAL (-22)
// Accepts optional "0x" / "0X" prefix.
FUNC_BEGIN lib_parse_hex
    ldrb w2, [x0]
    cbz w2, 4f
    cmp w2, #'0'
    b.ne 0f
    ldrb w3, [x0, #1]
    orr w3, w3, #0x20
    cmp w3, #'x'
    b.ne 0f
    add x0, x0, #2
    ldrb w2, [x0]
    cbz w2, 4f
0:
    mov x3, #0
1:
    ldrb w2, [x0], #1
    cbz w2, 3f
    sub w4, w2, #'0'
    cmp w4, #9
    b.ls 2f
    orr w4, w2, #0x20
    sub w4, w4, #'a'
    cmp w4, #5
    b.hi 4f
    add w4, w4, #10
2:
    lsl x3, x3, #4
    orr x3, x3, x4
    b 1b
3:
    str x3, [x1]
    mov w0, #E_OK
    ret
4:
    mov w0, #EINVAL
    ret
FUNC_END lib_parse_hex
