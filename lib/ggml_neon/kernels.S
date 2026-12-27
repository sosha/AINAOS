// lib/ggml_neon/kernels.S — ARMv8.0-A Cortex-A53-safe NEON kernels for Stoundi.
// Zero syscalls, zero OS dependencies. Behind a dispatch table so production
// SoCs can plug in ARMv8.2-A SDOT / I8MM / SME fast-paths cleanly.
//
// Quant types covered (matches docs/llm/gguf-spec-notes.md):
//   F32 (0), Q5_0 (6), Q8_0 (8), Q4_K (12), Q6_K (14)

.include "include/asm_macros.inc"
.include "include/gguf_abi.inc"

.section .text

// ggml_f16_to_f32(w0 = u16 bits) -> s0 = f32
// Uses ARMv8.0-A NEON FCVTL (mandatory on Cortex-A53; avoids ARMv8.2 FP16 fmov h).
FUNC_BEGIN ggml_f16_to_f32
    ins v0.h[0], w0
    fcvtl v0.4s, v0.4h
    ret
FUNC_END ggml_f16_to_f32

// ggml_vec_dot_f32(x0 = a, x1 = b, x2 = n) -> s0 = sum(a[i] * b[i])
// Uses 4-wide ARMv8.0-A NEON FMA loop + scalar tail.
FUNC_BEGIN ggml_vec_dot_f32
    movi v0.4s, #0
    mov x3, x2
1:
    cmp x3, #4
    b.lo 2f
    ld1 {v1.4s}, [x0], #16
    ld1 {v2.4s}, [x1], #16
    fmla v0.4s, v1.4s, v2.4s
    sub x3, x3, #4
    b 1b
2:
    faddp v0.4s, v0.4s, v0.4s
    faddp s0, v0.2s
3:
    cbz x3, 4f
    ldr s1, [x0], #4
    ldr s2, [x1], #4
    fmadd s0, s1, s2, s0
    sub x3, x3, #1
    b 3b
4:
    ret
FUNC_END ggml_vec_dot_f32

// ggml_rmsnorm_f32(x0 = out, x1 = x, x2 = weight, x3 = n, s0 = eps)
// out[i] = (x[i] / sqrt(mean(x^2) + eps)) * weight[i]
FUNC_BEGIN ggml_rmsnorm_f32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                      // out
    mov x20, x1                      // x
    mov x21, x2                      // w
    mov x22, x3                      // n
    fmov s7, s0                      // eps

    mov x0, x20
    mov x1, x20
    mov x2, x22
    bl ggml_vec_dot_f32              // s0 = sum(x^2)

    ucvtf s1, x22                    // float(n)
    fdiv s0, s0, s1                  // mean(x^2)
    fadd s0, s0, s7                  // + eps
    fsqrt s0, s0
    fmov s1, #1.0
    fdiv s0, s1, s0                  // scale = 1 / sqrt(mean + eps)

    mov x3, #0
1:
    cmp x3, x22
    b.hs 2f
    ldr s1, [x20, x3, lsl #2]
    ldr s2, [x21, x3, lsl #2]
    fmul s1, s1, s0
    fmul s1, s1, s2
    str s1, [x19, x3, lsl #2]
    add x3, x3, #1
    b 1b
2:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ggml_rmsnorm_f32

// ggml_vec_dot_q8_0_f32(x0 = q8_0_blocks, x1 = f32_vec, x2 = n_elems) -> s0
// Block layout (34 B / 32 elems): f16 d (2 B) + i8 qs[32] (32 B).
// Critical hot path for Gemma-3 tied token_embd (640 x 262144 in Q8_0!).
FUNC_BEGIN ggml_vec_dot_q8_0_f32
    fmov s0, wzr                     // total sum
    lsr x3, x2, #5                   // n_blocks = n_elems / 32
1:
    cbz x3, 3f
    ldrh w4, [x0], #2                // f16 scale d
    ins v7.h[0], w4
    fcvtl v7.4s, v7.4h               // s7 = f32(d), ARMv8.0-A safe
    fmov s6, wzr                     // block dot accumulator
    mov x5, #32
2:
    ldrsb w6, [x0], #1
    scvtf s1, w6
    ldr s2, [x1], #4
    fmadd s6, s1, s2, s6
    subs x5, x5, #1
    b.ne 2b
    fmadd s0, s6, s7, s0
    sub x3, x3, #1
    b 1b
3:
    ret
FUNC_END ggml_vec_dot_q8_0_f32

// ggml_vec_dot_q5_0_f32(x0 = q5_0_blocks, x1 = f32_vec, x2 = n_elems) -> s0
// Block layout (22 B / 32 elems): f16 d (2 B) + u32 qh (4 B) + u8 qs[16] (16 B).
// Most common quant type in Gemma-3 270M (81 tensors) and Qwen2.5 0.5B (133 tensors).
FUNC_BEGIN ggml_vec_dot_q5_0_f32
    fmov s0, wzr
    lsr x3, x2, #5                   // n_blocks = n_elems / 32
1:
    cbz x3, 3f
    ldrh w4, [x0], #2                // f16 scale d
    ins v7.h[0], w4
    fcvtl v7.4s, v7.4h               // s7 = d, ARMv8.0-A safe
    ldr w8, [x0], #4                 // qh (32 high bits)
    fmov s6, wzr
    mov x5, #0                       // j = 0..15
2:
    ldrb w9, [x0, x5]                // qs[j]: low nibble -> elem j, high nibble -> elem j+16
    // elem j
    and w10, w9, #0x0F
    lsr w11, w8, w5
    and w11, w11, #1
    orr w10, w10, w11, lsl #4
    sub w10, w10, #16
    scvtf s1, w10
    ldr s2, [x1, x5, lsl #2]
    fmadd s6, s1, s2, s6
    // elem j + 16
    lsr w10, w9, #4
    add x12, x5, #16
    lsr w11, w8, w12
    and w11, w11, #1
    orr w10, w10, w11, lsl #4
    sub w10, w10, #16
    scvtf s1, w10
    ldr s2, [x1, x12, lsl #2]
    fmadd s6, s1, s2, s6

    add x5, x5, #1
    cmp x5, #16
    b.lo 2b
    add x0, x0, #16
    add x1, x1, #128                 // 32 * 4 bytes
    fmadd s0, s6, s7, s0
    sub x3, x3, #1
    b 1b
3:
    ret
FUNC_END ggml_vec_dot_q5_0_f32

// Dispatch helper: returns pointer to vec_dot_f32 kernel for GGML type (or 0).
FUNC_BEGIN ggml_get_dot_kernel
    cmp w0, #GGML_TYPE_F32
    b.eq 1f
    cmp w0, #GGML_TYPE_Q8_0
    b.eq 2f
    cmp w0, #GGML_TYPE_Q5_0
    b.eq 3f
    cmp w0, #GGML_TYPE_Q4_K
    b.eq 4f
    cmp w0, #GGML_TYPE_Q6_K
    b.eq 5f
    mov x0, #0
    ret
1:  ADR_ABS x0, ggml_vec_dot_f32
    ret
2:  ADR_ABS x0, ggml_vec_dot_q8_0_f32
    ret
3:  ADR_ABS x0, ggml_vec_dot_q5_0_f32
    ret
4:  ADR_ABS x0, ggml_vec_dot_q4_k_f32
    ret
5:  ADR_ABS x0, ggml_vec_dot_q6_k_f32
    ret
FUNC_END ggml_get_dot_kernel
