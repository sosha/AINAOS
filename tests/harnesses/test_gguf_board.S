// tests/harnesses/test_gguf_board.S — Verifies g_board_desc validation & lib/gguf/parser.S.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/gguf_abi.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
out_nt:
    .zero 8
out_nkv:
    .zero 8
out_data:
    .zero 8

.section .rodata
.balign 8
tiny_gguf_start:
    .incbin "build/tiny_fixture.gguf"
tiny_gguf_end:

.balign 4
bad_magic:
    .ascii "XXXX"
    .word 3
    .quad 0, 0
msg_pass:
    .asciz "GGUF_BOARD_TEST: PASS\r\n"
msg_fail:
    .asciz "GGUF_BOARD_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. Validate g_board_desc memory map (non-overlapping windows)
    bl board_validate_memmap
    cbnz w0, fail

    // 2. Verify gguf_tensor_byte_size for all 5 real quant types
    mov w0, #GGML_TYPE_F32
    mov x1, #32
    bl gguf_tensor_byte_size
    cmp x0, #128
    b.ne fail

    mov w0, #GGML_TYPE_Q5_0
    mov x1, #32
    bl gguf_tensor_byte_size
    cmp x0, #22
    b.ne fail

    mov w0, #GGML_TYPE_Q8_0
    mov x1, #32
    bl gguf_tensor_byte_size
    cmp x0, #34
    b.ne fail

    mov w0, #GGML_TYPE_Q4_K
    mov x1, #256
    bl gguf_tensor_byte_size
    cmp x0, #144
    b.ne fail

    mov w0, #GGML_TYPE_Q6_K
    mov x1, #256
    bl gguf_tensor_byte_size
    cmp x0, #210
    b.ne fail

    // 3. Parse valid tiny GGUF v3 fixture (5 tensors, 6 KV entries)
    ADR_ABS x0, tiny_gguf_start
    ADR_ABS x1, tiny_gguf_end
    sub x1, x1, x0
    ADR_ABS x2, out_nt
    ADR_ABS x3, out_nkv
    ADR_ABS x4, out_data
    bl gguf_parse_header
    cbnz w0, fail

    ADR_ABS x2, out_nt
    ldr x5, [x2]
    cmp x5, #5
    b.ne fail
    ADR_ABS x3, out_nkv
    ldr x5, [x3]
    cmp x5, #6
    b.ne fail

    // 4. Reject bad magic cleanly with EINVAL
    ADR_ABS x0, bad_magic
    mov x1, #24
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl gguf_parse_header
    cmp w0, #EINVAL
    b.ne fail

    // 5. Reject truncated buffer cleanly with EINVAL
    ADR_ABS x0, tiny_gguf_start
    mov x1, #16
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl gguf_parse_header
    cmp w0, #EINVAL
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
