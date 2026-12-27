// lib/crc.S — Pure IEEE 802.3 CRC-32 helper (shared by expdb, notes, stage2, GGUF).

.include "include/asm_macros.inc"

.section .text

// lib_crc32_update(w0 = crc, x1 = buf, x2 = len) -> w0 = updated crc
// Pass initial crc = 0xFFFFFFFF and invert result (~crc) at end, or use lib_crc32.
FUNC_BEGIN lib_crc32_update
    LOAD32 w6, 0xEDB88320
1:
    cbz x2, 4f
    ldrb w3, [x1], #1
    eor w0, w0, w3
    mov w4, #8
2:
    tst w0, #1
    lsr w0, w0, #1
    b.eq 3f
    eor w0, w0, w6
3:
    subs w4, w4, #1
    b.ne 2b
    sub x2, x2, #1
    b 1b
4:
    ret
FUNC_END lib_crc32_update

// lib_crc32(x0 = buf, x1 = len) -> w0 = standard IEEE CRC-32
FUNC_BEGIN lib_crc32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x2, x1
    mov x1, x0
    mov w0, #0xFFFFFFFF
    bl lib_crc32_update
    mvn w0, w0
    ldp x29, x30, [sp], #16
    ret
FUNC_END lib_crc32
