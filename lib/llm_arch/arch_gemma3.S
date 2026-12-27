// lib/llm_arch/arch_gemma3.S — Gemma-3 270M architecture helpers (primary model).
// Verified hyperparameters (docs/llm/gguf-spec-notes.md):
//   block_count = 18, dim = 640, ffn = 2048, head_count = 4, head_count_kv = 1,
//   key_length = 256, sliding_window = 512, rms_eps = 1e-6, rope_base = 1e6,
//   vocab = 262144, tied Q8_0 token_embd.
//
// Provides:
//   gemma3_geglu_f32(x0=out, x1=gate, x2=up, x3=n)  — gelu_tanh(gate) * up
//   gemma3_rope_apply_f32(x0=vec, w1=head_dim, w2=pos, s0=freq_base) — placeholder stub w/ cos/sin

.include "include/asm_macros.inc"

.section .rodata
.balign 4
c_half:       .single 0.5
c_one:        .single 1.0
c_two:        .single 2.0
c_gelu_k:     .single 0.79788456   // sqrt(2 / pi)
c_gelu_c:     .single 0.044715

.section .text

// gemma3_tanh_f32(s0 = x) -> s0 = tanh(x) = (exp(2x) - 1) / (exp(2x) + 1)
FUNC_BEGIN gemma3_tanh_f32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADR_ABS x9, c_two
    ldr s1, [x9]
    fmul s0, s0, s1                  // 2x
    bl ggml_exp_f32                  // e = exp(2x)
    ADR_ABS x9, c_one
    ldr s1, [x9]
    fsub s2, s0, s1                  // e - 1
    fadd s3, s0, s1                  // e + 1
    fdiv s0, s2, s3
    ldp x29, x30, [sp], #16
    ret
FUNC_END gemma3_tanh_f32

// gemma3_geglu_f32(x0 = out, x1 = gate, x2 = up, x3 = n)
// out[i] = 0.5 * gate[i] * (1 + tanh(sqrt(2/pi) * (gate[i] + 0.044715 * gate[i]^3))) * up[i]
FUNC_BEGIN gemma3_geglu_f32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp d8, d9, [sp, #-16]!

    mov x19, x0                      // out
    mov x20, x1                      // gate
    mov x21, x2                      // up
    mov x22, x3                      // n
    mov x23, #0

1:
    cmp x23, x22
    b.hs 2f
    ldr s8, [x20, x23, lsl #2]       // g = gate[i]
    ldr s9, [x21, x23, lsl #2]       // u = up[i]
    fmul s0, s8, s8                  // g^2
    fmul s0, s0, s8                  // g^3
    ADR_ABS x9, c_gelu_c
    ldr s1, [x9]
    fmadd s0, s0, s1, s8             // g + c*g^3
    ADR_ABS x9, c_gelu_k
    ldr s1, [x9]
    fmul s0, s0, s1
    bl gemma3_tanh_f32
    ADR_ABS x9, c_one
    ldr s1, [x9]
    fadd s0, s0, s1                  // 1 + tanh(...)
    ADR_ABS x9, c_half
    ldr s1, [x9]
    fmul s0, s0, s1
    fmul s0, s0, s8                  // gelu(g)
    fmul s0, s0, s9                  // * u
    str s0, [x19, x23, lsl #2]
    add x23, x23, #1
    b 1b
2:
    ldp d8, d9, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END gemma3_geglu_f32
