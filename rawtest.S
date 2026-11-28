// Raw write test: write "RAWOK\n" to PL011 UARTDR directly, then halt.
.section .text
.align 4
.global _start
_start:
    movz x0, #0x9000
    movk x0, #0x0009, lsl #16   // x0 = 0x09000000 (PL011 UARTDR)
    adr x1, msg
1:
    ldrb w2, [x1], #1
    cbz w2, 2f
    strb w2, [x0]
    b 1b
2:
    wfi
    b 2b

.section .rodata
msg:
    .asciz "RAWOK\n"
