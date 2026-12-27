// lib/llm_arch/rope_attn.S — Pure ARMv8.0-A RoPE & GQA single-token attention.
// Zero libm! Uses range-reduced polynomial cos/sin and lib/ggml_neon/ops.S.
// Supports Gemma-3 (head_dim=256, n_heads=4, n_kv_heads=1, sliding_window=512),
// Qwen2.5 (head_dim=64, 14/2), and TinyLlama (head_dim=64, 32/4).

.include "include/asm_macros.inc"

.section .rodata
.balign 4
c_pi:      .single 3.14159265
c_inv_2pi: .single 0.15915494
c_twopi:   .single 6.28318531
c_half:    .single 0.5
c_sin_c3:  .single -0.16666667
c_sin_c5:  .single 0.00833333
c_sin_c7:  .single -0.00019841
c_cos_c2:  .single -0.5
c_cos_c4:  .single 0.04166667
c_cos_c6:  .single -0.00138889

.section .text

// ggml_sincos_f32(s0 = angle) -> s0 = sin(angle), s1 = cos(angle)
// Reduces angle mod 2*pi into [-pi, pi] then degree-5/4 minimax-style Taylor.
FUNC_BEGIN ggml_sincos_f32
    ADR_ABS x9, c_inv_2pi
    ldr s2, [x9]
    fmul s3, s0, s2
    frintn s3, s3
    ADR_ABS x9, c_twopi
    ldr s2, [x9]
    fmsub s0, s3, s2, s0             // r in [-pi, pi]

    // Fold to [-pi/2, pi/2] by negating cos sign if |r| > pi/2
    ADR_ABS x9, c_pi
    ldr s4, [x9]                     // pi
    ADR_ABS x9, c_half
    ldr s5, [x9]
    fmul s5, s4, s5                  // pi/2
    fmov s6, #1.0                    // cos sign = +1
    fabs s7, s0
    fcmp s7, s5
    b.le 1f
    fneg s6, s6                      // cos sign = -1
    fcmp s0, #0.0
    b.ge 2f
    fadd s0, s0, s4
    fneg s0, s0
    b 1f
2:
    fsub s0, s4, s0
1:
    // r in [-pi/2, pi/2]
    fmul s2, s0, s0                  // r^2
    // sin(r) = r * (1 + r^2 * (-1/6 + r^2 * (1/120 - r^2/5040)))
    ADR_ABS x9, c_sin_c7
    ldr s3, [x9]
    ADR_ABS x9, c_sin_c5
    ldr s4, [x9]
    fmadd s3, s3, s2, s4
    ADR_ABS x9, c_sin_c3
    ldr s4, [x9]
    fmadd s3, s3, s2, s4
    fmov s5, #1.0
    fmadd s3, s3, s2, s5
    fmul s0, s0, s3                  // sin

    // cos(r) = sign * (1 + r^2 * (-1/2 + r^2 * (1/24 - r^2/720)))
    ADR_ABS x9, c_cos_c6
    ldr s3, [x9]
    ADR_ABS x9, c_cos_c4
    ldr s4, [x9]
    fmadd s3, s3, s2, s4
    ADR_ABS x9, c_cos_c2
    ldr s4, [x9]
    fmadd s3, s3, s2, s4
    fmadd s3, s3, s2, s5
    fmul s1, s3, s6                  // cos
    ret
FUNC_END ggml_sincos_f32

// ggml_rope_pair_f32(x0 = qk_vec, w1 = head_dim, x2 = inv_freq_table_f32, s0 = pos_f32)
// Rotates pairs (v[2i], v[2i+1]) in place using precomputed inv_freq[i].
FUNC_BEGIN ggml_rope_pair_f32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp d8, d9, [sp, #-16]!

    mov x19, x0                      // vec
    lsr w20, w1, #1                  // half = head_dim / 2
    mov x21, x2                      // inv_freq
    fmov s8, s0                      // pos
    mov w22, #0

1:
    cmp w22, w20
    b.hs 2f
    ldr s0, [x21, x22, lsl #2]
    fmul s0, s0, s8                  // angle = pos * inv_freq[i]
    bl ggml_sincos_f32               // s0=sin, s1=cos
    lsl w9, w22, #1                  // 2*i
    ldr s2, [x19, x9, lsl #2]        // v0
    add w10, w9, #1                  // 2*i+1
    ldr s3, [x19, x10, lsl #2]       // v1
    // v0' = v0*cos - v1*sin ; v1' = v0*sin + v1*cos
    fmul s4, s2, s1
    fmsub s4, s3, s0, s4
    fmul s5, s2, s0
    fmadd s5, s3, s1, s5
    str s4, [x19, x9, lsl #2]
    str s5, [x19, x10, lsl #2]
    add w22, w22, #1
    b 1b
2:
    ldp d8, d9, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ggml_rope_pair_f32

// ggml_gqa_head_attn(x0 = out_head_f32, x1 = q_head_f32,
//                    x2 = kv_desc, w3 = layer, w4 = kv_head,
//                    w5 = head_dim, w6 = pos, x7 = scores_scratch_f32)
// Computes scaled dot-product attention over positions [start..pos] (respecting
// KV cache sliding window automatically) and writes weighted sum of V into out_head.
FUNC_BEGIN ggml_gqa_head_attn
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    stp d8, d9, [sp, #-16]!

    mov x19, x0                      // out_head
    mov x20, x1                      // q_head
    mov x21, x2                      // kv_desc
    mov w22, w3                      // layer
    mov w23, w4                      // kv_head
    mov w24, w5                      // head_dim
    mov w25, w6                      // pos
    mov x26, x7                      // scores scratch

    // inv_sqrt_d = 1 / sqrt(head_dim)
    ucvtf s0, w24
    fsqrt s0, s0
    fmov s1, #1.0
    fdiv s8, s1, s0

    // n_steps = min(pos + 1, kv_max_seq)
    add w27, w25, #1
    ldr w9, [x21, #0x0C]             // KV_OFF_MAX_SEQ_U32
    cmp w27, w9
    csel w27, w9, w27, hi
    sub w28, w25, w27
    add w28, w28, #1                 // start_pos = pos + 1 - n_steps

    // 1. Score loop: scores[t - start] = dot(q, K[layer, t, kv_head]) * inv_sqrt_d
    mov w9, #0
gqa_score_loop:
    cmp w9, w27
    b.hs gqa_softmax
    str w9, [sp, #-16]!
    mov x0, x21
    mov w1, w22
    add w2, w28, w9
    mov w3, #0                       // is_v = 0 (K)
    bl ggml_kv_slot_ptr
    mul w10, w23, w24
    add x0, x0, x10, lsl #2          // &K[kv_head * head_dim]
    mov x1, x20
    mov x2, x24
    bl ggml_vec_dot_f32
    fmul s0, s0, s8
    ldr w9, [sp], #16
    str s0, [x26, x9, lsl #2]
    add w9, w9, #1
    b gqa_score_loop

gqa_softmax:
    mov x0, x26
    mov x1, x27
    bl ggml_softmax_f32

    // 2. Zero out_head
    mov x9, #0
gqa_zero:
    cmp x9, x24
    b.hs gqa_accum
    str wzr, [x19, x9, lsl #2]
    add x9, x9, #1
    b gqa_zero

    // 3. Weighted V accumulation
gqa_accum:
    mov w9, #0
gqa_v_loop:
    cmp w9, w27
    b.hs gqa_done
    ldr s9, [x26, x9, lsl #2]        // weight
    str w9, [sp, #-16]!
    mov x0, x21
    mov w1, w22
    add w2, w28, w9
    mov w3, #1                       // is_v = 1 (V)
    bl ggml_kv_slot_ptr
    mul w10, w23, w24
    add x0, x0, x10, lsl #2          // &V[kv_head * head_dim]
    mov x11, #0
1:
    cmp x11, x24
    b.hs 2f
    ldr s0, [x19, x11, lsl #2]
    ldr s1, [x0, x11, lsl #2]
    fmadd s0, s9, s1, s0
    str s0, [x19, x11, lsl #2]
    add x11, x11, #1
    b 1b
2:
    ldr w9, [sp], #16
    add w9, w9, #1
    b gqa_v_loop

gqa_done:
    ldp d8, d9, [sp], #16
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ggml_gqa_head_attn
