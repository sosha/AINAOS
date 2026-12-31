// lib/utf8.S — Pure UTF-8 decoder/encoder supporting ASCII, Latin-1,
// Latin Extended-A (including U+0100 'Ā' and U+0101 'ā' for āinaUI),
// and BMP 3-byte codepoints (including U+2026 ellipsis).

.include "include/asm_macros.inc"

.equ UTF8_REPLACEMENT, 0xFFFD

.section .text

// lib_utf8_next(x0 = ptr, x1 = end_ptr, x2 = out_cp_u32_ptr) -> x0 = new_ptr
// Returns x0 == ptr only if ptr >= end_ptr. Invalid sequences yield U+FFFD
// and advance by 1 byte.
FUNC_BEGIN lib_utf8_next
    cmp x0, x1
    b.hs 9f
    ldrb w3, [x0]
    // 1-byte ASCII: 0xxxxxxx
    tbz w3, #7, 1f
    // 2-byte sequence: 110xxxxx 10xxxxxx (covers U+0080..U+07FF, incl. U+0101 'ā')
    and w4, w3, #0xE0
    cmp w4, #0xC0
    b.eq 2f
    // 3-byte sequence: 1110xxxx 10xxxxxx 10xxxxxx (covers U+0800..U+FFFF, incl. U+2026)
    and w4, w3, #0xF0
    cmp w4, #0xE0
    b.eq 3f
    b 8f
1:
    str w3, [x2]
    add x0, x0, #1
    ret
2:
    add x5, x0, #2
    cmp x5, x1
    b.hi 8f
    ldrb w6, [x0, #1]
    and w7, w6, #0xC0
    cmp w7, #0x80
    b.ne 8f
    and w3, w3, #0x1F
    and w6, w6, #0x3F
    orr w3, w6, w3, lsl #6
    cmp w3, #0x80
    b.lo 8f                          // reject overlong
    str w3, [x2]
    mov x0, x5
    ret
3:
    add x5, x0, #3
    cmp x5, x1
    b.hi 8f
    ldrb w6, [x0, #1]
    ldrb w7, [x0, #2]
    and w4, w6, #0xC0
    cmp w4, #0x80
    b.ne 8f
    and w4, w7, #0xC0
    cmp w4, #0x80
    b.ne 8f
    and w3, w3, #0x0F
    and w6, w6, #0x3F
    and w7, w7, #0x3F
    lsl w3, w3, #12
    orr w3, w3, w6, lsl #6
    orr w3, w3, w7
    cmp w3, #0x800
    b.lo 8f                          // reject overlong
    str w3, [x2]
    mov x0, x5
    ret
8:
    mov w3, #UTF8_REPLACEMENT
    str w3, [x2]
    add x0, x0, #1
    ret
9:
    str wzr, [x2]
    ret
FUNC_END lib_utf8_next
