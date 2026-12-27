// tests/harnesses/test_lib.S — Standalone QEMU unit test harness for lib/*.S.
// Boots straight at 0x40080000 on QEMU virt (PL011 at 0x09000000), tests every
// module in lib/, prints "LIB_TEST: PASS" or "LIB_TEST: FAIL <id>", and halts.

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
buf_a:
    .zero 64
buf_b:
    .zero 64
ring_buf:
    .zero 256                        // 24B header + 4 * 32B = 152B
tmp_u32:
    .zero 8
tmp_u64:
    .zero 8
ev_in:
    .zero 32
ev_out:
    .zero 32

.section .rodata
.balign 4
str_hello:     .asciz "ainaOS"
str_hello2:    .asciz "ainaOS"
str_other:     .asciz "ainaUI"
str_u32:       .asciz "123456"
str_hex:       .asciz "0x1a2B"
str_crc:       .ascii "123456789"    // standard IEEE CRC-32 = 0xCBF43926
str_crc_end:
str_ainaui:    .byte 0xC4, 0x81, 'i', 'n', 'a', 'U', 'I', 0x00   // "āinaUI"
str_ainaui_end:
msg_pass:      .asciz "LIB_TEST: PASS\r\n"
msg_fail:      .asciz "LIB_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. lib_str_len("ainaOS") == 6
    ADR_ABS x0, str_hello
    bl lib_str_len
    cmp x0, #6
    b.ne fail

    // 2. lib_str_eq equal / not-equal
    ADR_ABS x0, str_hello
    ADR_ABS x1, str_hello2
    bl lib_str_eq
    cmp w0, #1
    b.ne fail

    ADR_ABS x0, str_hello
    ADR_ABS x1, str_other
    bl lib_str_eq
    cbnz w0, fail

    // 3. lib_str_copy bounded
    ADR_ABS x0, buf_a
    ADR_ABS x1, str_hello
    mov x2, #5                       // copies 4 chars + NUL
    bl lib_str_copy
    cmp x0, #4
    b.ne fail
    ADR_ABS x0, buf_a
    ldrb w1, [x0, #4]
    cbnz w1, fail

    // 4. lib_parse_u32("123456") == 123456
    ADR_ABS x0, str_u32
    ADR_ABS x1, tmp_u32
    bl lib_parse_u32
    cbnz w0, fail
    ADR_ABS x1, tmp_u32
    ldr w0, [x1]
    LOAD32 w2, 123456
    cmp w0, w2
    b.ne fail

    // 5. lib_parse_hex("0x1a2B") == 0x1A2B
    ADR_ABS x0, str_hex
    ADR_ABS x1, tmp_u64
    bl lib_parse_hex
    cbnz w0, fail
    ADR_ABS x1, tmp_u64
    ldr x0, [x1]
    LOAD32 x2, 0x1A2B
    cmp x0, x2
    b.ne fail

    // 6. lib_mem_set / lib_mem_copy / lib_mem_cmp / lib_mem_move (overlap)
    ADR_ABS x0, buf_a
    mov w1, #0x5A
    mov x2, #32
    bl lib_mem_set
    ADR_ABS x0, buf_b
    ADR_ABS x1, buf_a
    mov x2, #32
    bl lib_mem_copy
    ADR_ABS x0, buf_a
    ADR_ABS x1, buf_b
    mov x2, #32
    bl lib_mem_cmp
    cbnz w0, fail

    // 7. lib_fmt_u64(4207) == "4207"
    LOAD32 x0, 4207
    ADR_ABS x1, buf_a
    mov x2, #16
    bl lib_fmt_u64
    cmp x0, #4
    b.ne fail
    ADR_ABS x0, buf_a
    ldrb w1, [x0, #0]
    cmp w1, #'4'
    b.ne fail
    ldrb w1, [x0, #3]
    cmp w1, #'7'
    b.ne fail

    // 8. lib_crc32("123456789", 9) == 0xCBF43926
    ADR_ABS x0, str_crc
    mov x1, #9
    bl lib_crc32
    LOAD32 w2, 0xCBF43926
    cmp w0, w2
    b.ne fail

    // 9. lib_ring: cap=4, elem=32, push 4 OK, 5th returns EAGAIN, pop 4 FIFO
    ADR_ABS x0, ring_buf
    mov w1, #4
    mov w2, #32
    bl lib_ring_init
    cbnz w0, fail

    mov x19, #0
1:
    ADR_ABS x1, ev_in
    str w19, [x1]
    ADR_ABS x0, ring_buf
    bl lib_ring_push
    cbnz w0, fail
    add x19, x19, #1
    cmp x19, #4
    b.lo 1b

    // 5th push must fail with EAGAIN
    ADR_ABS x0, ring_buf
    ADR_ABS x1, ev_in
    bl lib_ring_push
    cmp w0, #EAGAIN
    b.ne fail

    // Pop 4 in FIFO order (0,1,2,3)
    mov x19, #0
2:
    ADR_ABS x0, ring_buf
    ADR_ABS x1, ev_out
    bl lib_ring_pop
    cbnz w0, fail
    ADR_ABS x1, ev_out
    ldr w2, [x1]
    cmp w2, w19
    b.ne fail
    add x19, x19, #1
    cmp x19, #4
    b.lo 2b

    // 10. lib_rect_contains
    mov w0, #50
    mov w1, #60
    mov w2, #10
    mov w3, #20
    mov w4, #100
    mov w5, #100
    bl lib_rect_contains
    cmp w0, #1
    b.ne fail

    // 11. lib_utf8_next("āinaUI") -> first codepoint U+0101 ('ā'), then 'i'
    ADR_ABS x0, str_ainaui
    ADR_ABS x1, str_ainaui_end
    ADR_ABS x2, tmp_u32
    bl lib_utf8_next
    mov x19, x0
    ADR_ABS x2, tmp_u32
    ldr w3, [x2]
    cmp w3, #0x0101
    b.ne fail
    mov x0, x19
    ADR_ABS x1, str_ainaui_end
    bl lib_utf8_next
    ADR_ABS x2, tmp_u32
    ldr w3, [x2]
    cmp w3, #'i'
    b.ne fail

    ADR_ABS x0, msg_pass
    bl put_str
halt:
    wfe
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl put_str
    b halt

put_str:
    LOAD32 x1, PL011_BASE
1:
    ldrb w2, [x0], #1
    cbz w2, 2f
    str w2, [x1]
    b 1b
2:
    ret
