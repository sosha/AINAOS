// tests/harnesses/test_llm_e2e.S — Tests GGUF KV/tensor lookup, trig/RoPE,
// and GQA single-token attention (ARMv8.0-A Cortex-A53 safe).

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/gguf_abi.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
out_u32:     .zero 8
tensor_desc: .zero GGT_SIZE
kv_desc:     .zero 32
kv_buf:      .zero 4096
q_vec:       .zero 64
out_head:    .zero 64
scores:      .zero 64
inv_freq:    .zero 16

.section .rodata
.balign 8
tiny_gguf_start:
    .incbin "build/tiny_fixture.gguf"
tiny_gguf_end:
.balign 4
k_emb:       .asciz "gemma3.embedding_length"
k_blk:       .asciz "gemma3.block_count"
k_missing:   .asciz "gemma3.does_not_exist"
t_out:       .asciz "blk.0.attn_output.weight"
.balign 4
c_pi_half:   .single 1.57079633
c_tol:       .single 0.01
c_three:     .single 3.0
msg_pass:    .asciz "LLM_E2E_TEST: PASS\r\n"
msg_fail:    .asciz "LLM_E2E_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    mrs x0, cpacr_el1
    orr x0, x0, #(3 << 20)
    msr cpacr_el1, x0
    isb

    // 1. gguf_get_u32("gemma3.embedding_length") == 32
    ADR_ABS x19, tiny_gguf_start
    ADR_ABS x20, tiny_gguf_end
    sub x20, x20, x19                // size

    mov x0, x19
    mov x1, x20
    ADR_ABS x2, k_emb
    ADR_ABS x3, out_u32
    bl gguf_get_u32
    mov w21, #1
    cbnz w0, fail
    ADR_ABS x9, out_u32
    ldr w10, [x9]
    cmp w10, #32
    b.ne fail

    // 2. gguf_get_u32("gemma3.block_count") == 1
    mov x0, x19
    mov x1, x20
    ADR_ABS x2, k_blk
    ADR_ABS x3, out_u32
    bl gguf_get_u32
    mov w21, #2
    cbnz w0, fail
    ADR_ABS x9, out_u32
    ldr w10, [x9]
    cmp w10, #1
    b.ne fail

    // 3. missing KV returns ENOENT
    mov x0, x19
    mov x1, x20
    ADR_ABS x2, k_missing
    ADR_ABS x3, out_u32
    bl gguf_get_u32
    mov w21, #3
    cmp w0, #ENOENT
    b.ne fail

    // 4. gguf_find_tensor("blk.0.attn_output.weight") -> type=Q4_K, ne0=256, bytes=144
    mov x0, x19
    mov x1, x20
    ADR_ABS x2, t_out
    ADR_ABS x3, tensor_desc
    bl gguf_find_tensor
    mov w21, #4
    cbnz w0, fail
    ADR_ABS x9, tensor_desc
    ldr w10, [x9, #GGT_OFF_TYPE_U32]
    cmp w10, #GGML_TYPE_Q4_K
    b.ne fail
    ldr x10, [x9, #GGT_OFF_NE0_U64]
    cmp x10, #256
    b.ne fail
    ldr x10, [x9, #GGT_OFF_BYTE_SIZE_U64]
    cmp x10, #144
    b.ne fail

    // 5. ggml_sincos_f32(pi/2) -> sin ~ 1.0, cos ~ 0.0
    ADR_ABS x9, c_pi_half
    ldr s0, [x9]
    bl ggml_sincos_f32
    ADR_ABS x9, c_tol
    ldr s3, [x9]
    fmov s2, #1.0
    fsub s0, s0, s2
    fabs s0, s0
    mov w21, #5
    fcmp s0, s3
    b.hi fail
    fabs s1, s1
    fcmp s1, s3
    b.hi fail

    // 6. ggml_rope_pair_f32([1.0, 0.0], dim=2, inv_freq=[pi/2], pos=1.0) -> [0.0, 1.0]
    ADR_ABS x0, q_vec
    fmov s2, #1.0
    str s2, [x0, #0]
    str wzr, [x0, #4]
    ADR_ABS x2, inv_freq
    ADR_ABS x9, c_pi_half
    ldr s4, [x9]
    str s4, [x2, #0]
    mov w1, #2
    fmov s0, #1.0
    bl ggml_rope_pair_f32
    ADR_ABS x0, q_vec
    ldr s4, [x0, #0]
    ldr s5, [x0, #4]
    ADR_ABS x9, c_tol
    ldr s3, [x9]
    fabs s4, s4
    mov w21, #6
    fcmp s4, s3
    b.hi fail
    fmov s2, #1.0
    fsub s5, s5, s2
    fabs s5, s5
    fcmp s5, s3
    b.hi fail

    // 7. ggml_gqa_head_attn: 2 cached positions, both V=[3.0, 3.0, 3.0, 3.0] => out=[3.0,...]
    ADR_ABS x0, kv_desc
    ADR_ABS x1, kv_buf
    mov x2, #4096
    mov w3, #1                       // layers
    mov w4, #8                       // max_seq
    mov w5, #4                       // kv_dim
    mov w6, #4                       // sliding_window
    bl ggml_kv_init
    mov w21, #7
    cbnz w0, fail

    ADR_ABS x9, c_three
    ldr s10, [x9]
    // Store V at pos=0 and pos=1
    mov w22, #0
1:
    ADR_ABS x0, kv_desc
    mov w1, #0
    mov w2, w22
    mov w3, #1                       // is_v
    bl ggml_kv_slot_ptr
    str s10, [x0, #0]
    str s10, [x0, #4]
    str s10, [x0, #8]
    str s10, [x0, #12]
    ADR_ABS x0, kv_desc
    mov w1, #0
    mov w2, w22
    mov w3, #0                       // is_k = 0s
    bl ggml_kv_slot_ptr
    str wzr, [x0, #0]
    str wzr, [x0, #4]
    str wzr, [x0, #8]
    str wzr, [x0, #12]
    add w22, w22, #1
    cmp w22, #2
    b.lo 1b

    ADR_ABS x0, out_head
    ADR_ABS x1, q_vec
    ADR_ABS x2, kv_desc
    mov w3, #0                       // layer
    mov w4, #0                       // kv_head
    mov w5, #4                       // head_dim
    mov w6, #1                       // pos = 1 (attends over pos 0 & 1)
    ADR_ABS x7, scores
    bl ggml_gqa_head_attn

    ADR_ABS x0, out_head
    ldr s0, [x0, #0]
    ADR_ABS x9, c_three
    ldr s1, [x9]
    fsub s0, s0, s1
    fabs s0, s0
    ADR_ABS x9, c_tol
    ldr s3, [x9]
    fcmp s0, s3
    b.hi fail

    ADR_ABS x0, msg_pass
    bl put_str
halt:
    wfe
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl put_str
    LOAD32 x1, PL011_BASE
    add w21, w21, #'0'
    str w21, [x1]
    mov w2, #'\r'
    str w2, [x1]
    mov w2, #'\n'
    str w2, [x1]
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
