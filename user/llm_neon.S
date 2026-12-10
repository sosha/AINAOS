// user/llm_neon.S — ARMv8.0-A (Cortex-A53) NEON tiny transformer runtime (#67, #68).
//
// Matches tools/gen_tiny_llm.py reference math cleanly in pure AArch64 NEON:
//   - llm_quantize_q8(x0=dst_i8, x1=src_f32, x2=n) -> s0 = scale
//   - llm_gemv_q8(x0=dst_f32, x1=W_i8, x2=W_s, x3=x_i8, s0=x_s, x4=rows, x5=cols)
//   - llm_rmsnorm(x0=dst_f32, x1=x_f32, x2=gamma_f32, x3=n)
//   - llm_softmax(x0=x_f32, x1=n)
//   - llm_silu_mul(x0=gate_f32, x1=up_f32, x2=n)
//   - llm_forward_step(x0=model_hdr, x1=state_buf, x2=token_id, x3=pos) -> x0 = logits_f32
//   - llm_argmax(x0=logits_f32, x1=n) -> w0 = best_token_id
//
// Placed in .text.llm.code so the entire .text.llm.* slice is self-contained
// and PIC-safe when copied into PID 1's EL0 user slab at USER_VA_BASE.

.equ LLM_DIM,      32
.equ LLM_FFN,      64
.equ LLM_LAYERS,   2
.equ LLM_HEADS,    4
.equ LLM_HDIM,     8
.equ LLM_VOCAB,    128
.equ LLM_MAX_SEQ,  48

// state_buf layout (total 0x7000 = 28 KB inside USER_BIG_VA)
.equ ST_X,         0x0000
.equ ST_XB,        0x0100
.equ ST_XB2,       0x0200
.equ ST_Q,         0x0300
.equ ST_ATT,       0x0400
.equ ST_HB,        0x0500
.equ ST_HB2,       0x0600
.equ ST_XQ,        0x0700
.equ ST_SCORES,    0x0800
.equ ST_LOGITS,    0x0900
.equ ST_KV_K,      0x1000            // 2 * 48 * 32 * 4 = 12,288 (0x3000)
.equ ST_KV_V,      0x4000            // 2 * 48 * 32 * 4 = 12,288 (0x3000)

// Byte offsets from llm_model_blob (exact match to tools/gen_tiny_llm.py)
.equ MOD_HDR_SIZE,    32
.equ MOD_TOK_Q,       32
.equ MOD_TOK_S,       (MOD_TOK_Q + LLM_VOCAB * LLM_DIM)             // 4128
.equ MOD_L0_BASE,     (MOD_TOK_S + LLM_VOCAB * 4)                   // 4640
.equ LYR_RMS_ATT,     0
.equ LYR_WQ_Q,        128
.equ LYR_WQ_S,        1152
.equ LYR_WK_Q,        1280
.equ LYR_WK_S,        2304
.equ LYR_WV_Q,        2432
.equ LYR_WV_S,        3456
.equ LYR_WO_Q,        3584
.equ LYR_WO_S,        4608
.equ LYR_RMS_FFN,     4736
.equ LYR_W1_Q,        4864
.equ LYR_W1_S,        6912
.equ LYR_W2_Q,        7168
.equ LYR_W2_S,        9216
.equ LYR_W3_Q,        9344
.equ LYR_W3_S,        11392
.equ LYR_SIZE,        11648
.equ MOD_RMS_OUT,     (MOD_L0_BASE + LLM_LAYERS * LYR_SIZE)         // 27936
.equ MOD_WCLS_Q,      (MOD_RMS_OUT + LLM_DIM * 4)                   // 28064
.equ MOD_WCLS_S,      (MOD_WCLS_Q + LLM_VOCAB * LLM_DIM)            // 32160

.section .llm.code, "ax"
.align 4

// llm_quantize_q8(x0 = dst_i8, x1 = src_f32, x2 = n) -> s0 = scale
// n must be a multiple of 16 (>= 16).
.global llm_quantize_q8
.type llm_quantize_q8, @function
llm_quantize_q8:
    eor v0.16b, v0.16b, v0.16b
    mov x9, x1
    mov x10, x2
1:
    ld1 {v1.4s}, [x9], #16
    fabs v1.4s, v1.4s
    fmax v0.4s, v0.4s, v1.4s
    subs x10, x10, #4
    b.hi 1b

    fmaxv s0, v0.4s                  // s0 = max_abs
    movz w9, #0xE6FF
    movk w9, #0x2EDB, lsl #16        // 1e-10f threshold
    fmov s2, w9
    fcmp s0, s2
    b.ge 2f

    // Zero vector: store 0s and return scale = 1.0f
    eor v6.16b, v6.16b, v6.16b
    mov x9, x0
    mov x10, x2
10:
    st1 {v6.16b}, [x9], #16
    subs x10, x10, #16
    b.hi 10b
    fmov s0, #1.0
    ret
2:
    movz w9, #0x0000
    movk w9, #0x42FE, lsl #16        // 127.0f
    fmov s1, w9
    fdiv s2, s1, s0                  // s2 = inv_scale = 127 / max_abs
    fdiv s0, s0, s1                  // s0 = scale = max_abs / 127 (return val)
    dup v2.4s, v2.s[0]

    mov w9, #-127
    dup v7.16b, w9                   // clamp lower bound -127
    mov x9, x1
    mov x10, x0
    mov x11, x2
3:
    ld1 {v3.4s}, [x9], #16
    fmul v3.4s, v3.4s, v2.4s
    fcvtns v3.4s, v3.4s
    sqxtn v4.4h, v3.4s

    ld1 {v3.4s}, [x9], #16
    fmul v3.4s, v3.4s, v2.4s
    fcvtns v3.4s, v3.4s
    sqxtn2 v4.8h, v3.4s

    ld1 {v3.4s}, [x9], #16
    fmul v3.4s, v3.4s, v2.4s
    fcvtns v3.4s, v3.4s
    sqxtn v5.4h, v3.4s

    ld1 {v3.4s}, [x9], #16
    fmul v3.4s, v3.4s, v2.4s
    fcvtns v3.4s, v3.4s
    sqxtn2 v5.8h, v3.4s

    sqxtn v6.8b, v4.8h
    sqxtn2 v6.16b, v5.8h
    smax v6.16b, v6.16b, v7.16b
    st1 {v6.16b}, [x10], #16

    subs x11, x11, #16
    b.hi 3b
    ret

// llm_gemv_q8(x0 = dst_f32, x1 = W_i8, x2 = W_scales_f32, x3 = x_i8, s0 = x_scale, x4 = rows, x5 = cols)
// ARMv8.0-A Cortex-A53 universal NEON int8 GEMV using smull/smull2 + saddlp.
.global llm_gemv_q8
.type llm_gemv_q8, @function
llm_gemv_q8:
    cbz x4, 9f
row_loop:
    eor v4.16b, v4.16b, v4.16b       // i32 accumulator
    mov x9, x3
    mov x10, x5
col_loop:
    ld1 {v1.16b}, [x1], #16
    ld1 {v2.16b}, [x9], #16
    smull  v5.8h, v1.8b, v2.8b
    smull2 v6.8h, v1.16b, v2.16b
    saddlp v5.4s, v5.8h
    saddlp v6.4s, v6.8h
    add v4.4s, v4.4s, v5.4s
    add v4.4s, v4.4s, v6.4s
    subs x10, x10, #16
    b.hi col_loop

    addv s5, v4.4s
    scvtf s5, s5
    ldr s6, [x2], #4
    fmul s6, s6, s0
    fmul s5, s5, s6
    str s5, [x0], #4

    subs x4, x4, #1
    b.ne row_loop
9:
    ret

// llm_rmsnorm(x0 = dst_f32, x1 = x_f32, x2 = gamma_f32, x3 = n)
// n must be multiple of 4 (>= 4).
.global llm_rmsnorm
.type llm_rmsnorm, @function
llm_rmsnorm:
    eor v0.16b, v0.16b, v0.16b
    mov x9, x1
    mov x10, x3
1:
    ld1 {v1.4s}, [x9], #16
    fmla v0.4s, v1.4s, v1.4s
    subs x10, x10, #4
    b.hi 1b

    faddp v0.4s, v0.4s, v0.4s
    faddp s0, v0.2s
    ucvtf s1, x3
    fdiv s0, s0, s1
    movz w9, #0xC5AC
    movk w9, #0x3727, lsl #16        // 1e-5f
    fmov s2, w9
    fadd s0, s0, s2
    fsqrt s0, s0
    fmov s1, #1.0
    fdiv s0, s1, s0
    dup v2.4s, v0.s[0]

    mov x9, x0
    mov x10, x1
    mov x11, x2
    mov x12, x3
2:
    ld1 {v3.4s}, [x10], #16
    ld1 {v4.4s}, [x11], #16
    fmul v3.4s, v3.4s, v2.4s
    fmul v3.4s, v3.4s, v4.4s
    st1 {v3.4s}, [x9], #16
    subs x12, x12, #4
    b.hi 2b
    ret

// llm_expf_s0() — scalar float32 exp(s0) -> s0. Clobbers only s0-s7, w9.
.global llm_expf_s0
.type llm_expf_s0, @function
llm_expf_s0:
    // Clamp [-20.0f, 20.0f]
    movz w9, #0x0000
    movk w9, #0xC1A0, lsl #16        // -20.0f
    fmov s1, w9
    fmaxnm s0, s0, s1
    movz w9, #0x0000
    movk w9, #0x41A0, lsl #16        // +20.0f
    fmov s1, w9
    fminnm s0, s0, s1

    // k = round(x / ln2), r = x - k * ln2
    movz w9, #0xAA3B
    movk w9, #0x3FB8, lsl #16        // 1/ln2 = 1.44269504f
    fmov s1, w9
    fmul s2, s0, s1
    fcvtns w9, s2                    // w9 = k
    scvtf s2, w9
    movz w10, #0x7218
    movk w10, #0x3F31, lsl #16       // ln2 = 0.69314718f
    fmov s3, w10
    fmsub s3, s2, s3, s0             // s3 = r = s0 - k * ln2

    // Degree-5 Horner polynomial on r: 1 + r*(1 + r*(0.5 + r*(1/6 + r*(1/24 + r/120))))
    movz w10, #0x2222
    movk w10, #0x3C08, lsl #16       // 1/120 = 0.00833333f
    fmov s4, w10
    movz w10, #0xAAAB
    movk w10, #0x3D2A, lsl #16       // 1/24 = 0.04166667f
    fmov s5, w10
    fmadd s4, s4, s3, s5

    movz w10, #0xAAAB
    movk w10, #0x3E2A, lsl #16       // 1/6 = 0.16666667f
    fmov s5, w10
    fmadd s4, s4, s3, s5

    fmov s5, #0.5
    fmadd s4, s4, s3, s5

    fmov s5, #1.0
    fmadd s4, s4, s3, s5
    fmadd s4, s4, s3, s5             // s4 = exp(r)

    // Multiply by 2^k via IEEE 754 exponent
    add w9, w9, #127
    lsl w9, w9, #23
    fmov s6, w9
    fmul s0, s4, s6
    ret

// llm_softmax(x0 = x_f32, x1 = n)
.global llm_softmax
.type llm_softmax, @function
llm_softmax:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp d8, d9, [sp, #-16]!

    cbz x1, 9f
    mov x19, x0                      // x_f32
    mov x20, x1                      // n

    // 1. max
    ldr s8, [x19]                    // max_val
    mov x9, #1
1:
    cmp x9, x20
    b.hs 2f
    ldr s1, [x19, x9, lsl #2]
    fmaxnm s8, s8, s1
    add x9, x9, #1
    b 1b
2:
    // 2. exp(x - max) & sum
    eor v9.16b, v9.16b, v9.16b       // s9 = sum = 0.0
    mov x9, #0
3:
    cmp x9, x20
    b.hs 4f
    ldr s0, [x19, x9, lsl #2]
    fsub s0, s0, s8
    stp x9, xzr, [sp, #-16]!
    bl llm_expf_s0
    ldp x9, xzr, [sp], #16
    str s0, [x19, x9, lsl #2]
    fadd s9, s9, s0
    add x9, x9, #1
    b 3b
4:
    // 3. divide by sum
    mov x9, #0
5:
    cmp x9, x20
    b.hs 9f
    ldr s0, [x19, x9, lsl #2]
    fdiv s0, s0, s9
    str s0, [x19, x9, lsl #2]
    add x9, x9, #1
    b 5b
9:
    ldp d8, d9, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// llm_silu_mul(x0 = gate_f32, x1 = up_f32, x2 = n)
// Computes gate[i] = (gate[i] / (1 + exp(-gate[i]))) * up[i]
.global llm_silu_mul
.type llm_silu_mul, @function
llm_silu_mul:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2

    mov x9, #0
1:
    cmp x9, x21
    b.hs 9f
    ldr s0, [x19, x9, lsl #2]
    fneg s0, s0
    stp x9, xzr, [sp, #-16]!
    bl llm_expf_s0
    ldp x9, xzr, [sp], #16
    fmov s1, #1.0
    fadd s0, s0, s1
    ldr s2, [x19, x9, lsl #2]
    fdiv s2, s2, s0
    ldr s3, [x20, x9, lsl #2]
    fmul s2, s2, s3
    str s2, [x19, x9, lsl #2]
    add x9, x9, #1
    b 1b
9:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// llm_forward_step(x0 = model_hdr, x1 = state_buf, x2 = token_id, x3 = pos) -> x0 = logits_f32
.global llm_forward_step
.type llm_forward_step, @function
llm_forward_step:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    stp d8, d9, [sp, #-16]!

    mov x19, x0                      // model_hdr
    mov x20, x1                      // state_buf
    and x21, x2, #0x7f               // token_id
    mov x22, x3                      // pos (0..MAX_SEQ-1)

    // ---- Runtime model dims: spill blob header fields to a stack frame ----
    // [sp,#0]=DIM [sp,#8]=FFN [sp,#16]=LAYERS [sp,#24]=HEADS [sp,#32]=VOCAB
    // [sp,#40]=MAX_SEQ. (Replaces the compile-time LLM_* immediates for all
    // compute geometry; blob tensor offsets LYR_*/ST_* remain .equ for now.)
    sub sp, sp, #64
    ldrsw x9, [x19]
    str x9, [sp]
    ldrsw x9, [x19, #4]
    str x9, [sp, #8]
    ldrsw x9, [x19, #8]
    str x9, [sp, #16]
    ldrsw x9, [x19, #12]
    str x9, [sp, #24]
    ldrsw x9, [x19, #16]
    str x9, [sp, #32]
    ldrsw x9, [x19, #20]
    str x9, [sp, #40]

    // 1. Dequantize token embedding into state.x[0..DIM-1]
    movz x9, #MOD_TOK_Q
    add x9, x19, x9
    ldr x10, [sp]                    // DIM
    mul x10, x21, x10                // token * DIM (byte offset)
    add x9, x9, x10
    // MOD_TOK_S = 32 + VOCAB*DIM (runtime)
    ldr x10, [sp, #32]               // VOCAB
    ldr x14, [sp]                    // DIM
    mul x10, x10, x14                // VOCAB*DIM
    add x10, x10, #32                // MOD_TOK_S
    add x10, x19, x10
    ldr s0, [x10, x21, lsl #2]       // tok_scale
    add x11, x20, #ST_X
    mov x12, #0
    ldr x14, [sp]                    // DIM bound
1:
    ldrsb w13, [x9, x12]
    scvtf s1, w13
    fmul s1, s1, s0
    str s1, [x11, x12, lsl #2]
    add x12, x12, #1
    cmp x12, x14
    b.lo 1b

    // 2. Transformer layers loop (x23 = layer_idx 0..LAYERS-1)
    mov x23, #0
layer_loop:
    ldr x9, [sp, #16]                // LAYERS
    cmp x23, x9
    b.hs layers_done

    mov x9, #LYR_SIZE
    mul x9, x23, x9
    // MOD_L0_BASE = 32 + VOCAB*(DIM+4) (runtime)
    ldr x10, [sp, #32]               // VOCAB
    ldr x11, [sp]                    // DIM
    add x11, x11, #4
    mul x10, x10, x11
    add x10, x10, #32
    add x10, x9, x10
    add x24, x19, x10                // x24 = layer weights base

    // Attention RMSNorm: xb = rmsnorm(x, rms_att)
    add x0, x20, #ST_XB
    add x1, x20, #ST_X
    add x2, x24, #LYR_RMS_ATT
    ldr x3, [sp]
    bl llm_rmsnorm

    // Quantize xb -> xq (s8 = x_scale)
    add x0, x20, #ST_XQ
    add x1, x20, #ST_XB
    ldr x2, [sp]
    bl llm_quantize_q8
    fmov s8, s0

    // Q = Wq @ xq
    add x0, x20, #ST_Q
    add x1, x24, #LYR_WQ_Q
    add x2, x24, #LYR_WQ_S
    add x3, x20, #ST_XQ
    fmov s0, s8
    ldr x4, [sp]
    ldr x5, [sp]
    bl llm_gemv_q8

    // KV cache destination for (layer, pos): slot = (layer * MAX_SEQ + pos) * (DIM*4)
    ldr x9, [sp, #40]                // MAX_SEQ
    mul x9, x23, x9                  // layer * MAX_SEQ
    add x9, x9, x22                  // + pos
    ldr x10, [sp]                    // DIM
    mul x25, x9, x10                 // slot * DIM
    lsl x25, x25, #2                 // slot * DIM * 4 (byte offset)

    // K -> kv_k[layer, pos]
    movz x9, #ST_KV_K
    add x9, x20, x9
    add x0, x9, x25
    add x1, x24, #LYR_WK_Q
    add x2, x24, #LYR_WK_S
    add x3, x20, #ST_XQ
    fmov s0, s8
    ldr x4, [sp]
    ldr x5, [sp]
    bl llm_gemv_q8

    // V -> kv_v[layer, pos]
    movz x9, #ST_KV_V
    add x9, x20, x9
    add x0, x9, x25
    add x1, x24, #LYR_WV_Q
    add x2, x24, #LYR_WV_S
    add x3, x20, #ST_XQ
    fmov s0, s8
    ldr x4, [sp]
    ldr x5, [sp]
    bl llm_gemv_q8

    // Multi-head causal attention (x26 = head 0..HEADS-1)
    // HEAD_DIM = DIM / HEADS; attn_scale = 1/sqrt(HEAD_DIM)
    ldr x9, [sp]                     // DIM
    ldr x10, [sp, #24]               // HEADS
    udiv x9, x9, x10                 // x9 = HEAD_DIM
    cmp x9, #16
    b.eq 10f
    movz w9, #0x04F3
    movk w9, #0x3EB5, lsl #16        // 1/sqrt(8) = 0.35355339f
    b 11f
10:
    movz w9, #0x0000
    movk w9, #0x3E80, lsl #16        // 1/sqrt(16) = 0.25f
11:
    fmov s9, w9                      // s9 = attn_scale

    ldr x9, [sp, #40]                // MAX_SEQ
    mul x9, x23, x9                  // layer * MAX_SEQ
    ldr x10, [sp]                    // DIM
    mul x25, x9, x10                 // layer*MAX_SEQ*DIM
    lsl x25, x25, #2                 // base byte offset of layer KV in st.kv_k/v

    mov x26, #0
head_loop:
    ldr x9, [sp, #24]                // HEADS
    cmp x26, x9
    b.hs heads_done
    // head_byte_off = head * HEAD_DIM * 4
    ldr x9, [sp]                     // DIM
    ldr x10, [sp, #24]               // HEADS
    udiv x9, x9, x10                 // HEAD_DIM
    mul x27, x26, x9
    lsl x27, x27, #2                 // head * HEAD_DIM * 4 (byte offset)

    // Compute scores[0..pos]
    mov x28, #0                      // t = 0..pos
score_t_loop:
    cmp x28, x22
    b.hi score_t_done

    add x9, x20, #ST_Q
    add x9, x9, x27                  // qh
    movz x10, #ST_KV_K
    add x10, x20, x10
    add x10, x10, x25
    // t offset = t * (DIM*4) bytes (runtime)
    ldr x11, [sp]                    // DIM
    mul x11, x28, x11
    lsl x11, x11, #2
    add x10, x10, x11
    add x10, x10, x27                // kh[t]

    eor v0.16b, v0.16b, v0.16b
    ld1 {v1.4s, v2.4s}, [x9]         // 8 floats (HEAD_DIM=8)
    ld1 {v3.4s, v4.4s}, [x10]
    fmla v0.4s, v1.4s, v3.4s
    fmla v0.4s, v2.4s, v4.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp s0, v0.2s
    fmul s0, s0, s9

    add x11, x20, #ST_SCORES
    str s0, [x11, x28, lsl #2]
    add x28, x28, #1
    b score_t_loop
score_t_done:

    // Softmax scores[0..pos]
    add x0, x20, #ST_SCORES
    add x1, x22, #1
    bl llm_softmax

    // Zero att[head] (8 floats) then accumulate weighted vh[t]
    add x9, x20, #ST_ATT
    add x9, x9, x27
    eor v0.16b, v0.16b, v0.16b
    eor v1.16b, v1.16b, v1.16b
    mov x28, #0
agg_t_loop:
    cmp x28, x22
    b.hi agg_t_done
    add x11, x20, #ST_SCORES
    ldr s2, [x11, x28, lsl #2]
    dup v2.4s, v2.s[0]

    movz x10, #ST_KV_V
    add x10, x20, x10
    add x10, x10, x25
    // t offset = t * (DIM*4) bytes (runtime)
    ldr x11, [sp]                    // DIM
    mul x11, x28, x11
    lsl x11, x11, #2
    add x10, x10, x11
    add x10, x10, x27
    ld1 {v3.4s, v4.4s}, [x10]
    fmla v0.4s, v3.4s, v2.4s
    fmla v1.4s, v4.4s, v2.4s
    add x28, x28, #1
    b agg_t_loop
agg_t_done:
    st1 {v0.4s, v1.4s}, [x9]

    add x26, x26, #1
    b head_loop
heads_done:

    // Output proj: xb2 = Wo @ quant(att), x += xb2
    add x0, x20, #ST_XQ
    add x1, x20, #ST_ATT
    ldr x2, [sp]
    bl llm_quantize_q8
    fmov s8, s0

    add x0, x20, #ST_XB2
    add x1, x24, #LYR_WO_Q
    movz x9, #LYR_WO_S
    add x2, x24, x9
    add x3, x20, #ST_XQ
    fmov s0, s8
    ldr x4, [sp]
    ldr x5, [sp]
    bl llm_gemv_q8

    add x9, x20, #ST_X
    add x10, x20, #ST_XB2
    ldr x11, [sp]
2:
    ld1 {v0.4s}, [x9]
    ld1 {v1.4s}, [x10], #16
    fadd v0.4s, v0.4s, v1.4s
    st1 {v0.4s}, [x9], #16
    subs x11, x11, #4
    b.hi 2b

    // FFN RMSNorm + SwiGLU: hb = W1(xb), hb2 = W3(xb), hb = silu(hb) * hb2
    add x0, x20, #ST_XB
    add x1, x20, #ST_X
    movz x9, #LYR_RMS_FFN
    add x2, x24, x9
    ldr x3, [sp]
    bl llm_rmsnorm

    add x0, x20, #ST_XQ
    add x1, x20, #ST_XB
    ldr x2, [sp]
    bl llm_quantize_q8
    fmov s8, s0

    add x0, x20, #ST_HB
    movz x9, #LYR_W1_Q
    add x1, x24, x9
    movz x9, #LYR_W1_S
    add x2, x24, x9
    add x3, x20, #ST_XQ
    fmov s0, s8
    ldr x4, [sp, #8]
    ldr x5, [sp]
    bl llm_gemv_q8

    add x0, x20, #ST_HB2
    movz x9, #LYR_W3_Q
    add x1, x24, x9
    movz x9, #LYR_W3_S
    add x2, x24, x9
    add x3, x20, #ST_XQ
    fmov s0, s8
    ldr x4, [sp, #8]
    ldr x5, [sp]
    bl llm_gemv_q8

    add x0, x20, #ST_HB
    add x1, x20, #ST_HB2
    ldr x2, [sp, #8]
    bl llm_silu_mul

    // Down proj: xb2 = W2(quant(hb)), x += xb2
    add x0, x20, #ST_XQ
    add x1, x20, #ST_HB
    ldr x2, [sp, #8]
    bl llm_quantize_q8
    fmov s8, s0

    add x0, x20, #ST_XB2
    movz x9, #LYR_W2_Q
    add x1, x24, x9
    movz x9, #LYR_W2_S
    add x2, x24, x9
    add x3, x20, #ST_XQ
    fmov s0, s8
    ldr x4, [sp]
    ldr x5, [sp, #8]
    bl llm_gemv_q8

    add x9, x20, #ST_X
    add x10, x20, #ST_XB2
    ldr x11, [sp]
3:
    ld1 {v0.4s}, [x9]
    ld1 {v1.4s}, [x10], #16
    fadd v0.4s, v0.4s, v1.4s
    st1 {v0.4s}, [x9], #16
    subs x11, x11, #4
    b.hi 3b

    add x23, x23, #1
    b layer_loop

layers_done:
    // Final RMSNorm + wcls logits
    add x0, x20, #ST_X
    add x1, x20, #ST_X
    // MOD_RMS_OUT = MOD_L0_BASE + LAYERS*LYR_SIZE (runtime; LYR_SIZE still .equ)
    ldr x9, [sp, #32]                // VOCAB
    ldr x10, [sp]                    // DIM
    add x10, x10, #4
    mul x9, x9, x10                  // VOCAB*(DIM+4)
    add x9, x9, #32                  // MOD_L0_BASE
    ldr x10, [sp, #16]               // LAYERS
    mov x11, #LYR_SIZE
    mul x10, x10, x11                // LAYERS*LYR_SIZE
    add x9, x9, x10                  // MOD_RMS_OUT
    add x2, x19, x9                  // &rms_out
    ldr x3, [sp]                     // DIM
    bl llm_rmsnorm

    add x0, x20, #ST_XQ
    add x1, x20, #ST_X
    ldr x2, [sp]                     // DIM
    bl llm_quantize_q8
    fmov s8, s0

    add x0, x20, #ST_LOGITS
    // MOD_WCLS_Q = MOD_RMS_OUT + DIM*4; MOD_WCLS_S = MOD_WCLS_Q + VOCAB*DIM
    ldr x9, [sp, #32]                // VOCAB
    ldr x10, [sp]                    // DIM
    ldr x11, [sp]                    // DIM
    add x11, x11, #4
    mul x9, x9, x11                  // VOCAB*(DIM+4)
    add x9, x9, #32                  // MOD_L0_BASE
    ldr x11, [sp, #16]               // LAYERS
    mov x12, #LYR_SIZE
    mul x11, x11, x12                // LAYERS*LYR_SIZE
    add x9, x9, x11                  // MOD_RMS_OUT
    lsl x10, x10, #2                 // DIM*4
    add x9, x9, x10                  // MOD_WCLS_Q
    add x1, x19, x9                  // &wcls_q
    ldr x10, [sp, #32]               // VOCAB
    ldr x11, [sp]                    // DIM
    mul x10, x10, x11                // VOCAB*DIM
    add x9, x9, x10                  // MOD_WCLS_S
    add x2, x19, x9                  // &wcls_s
    add x3, x20, #ST_XQ
    fmov s0, s8
    ldr x4, [sp, #32]                // VOCAB (rows)
    ldr x5, [sp]                     // DIM (cols)
    bl llm_gemv_q8

    add x0, x20, #ST_LOGITS

    add sp, sp, #64                  // drop dims spill
    ldp d8, d9, [sp], #16
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// llm_argmax(x0 = logits_f32, x1 = n) -> w0 = argmax index
.global llm_argmax
.type llm_argmax, @function
llm_argmax:
    cbz x1, 9f
    ldr s0, [x0]                     // best_val
    mov w2, #0                       // best_idx
    mov x3, #1
1:
    cmp x3, x1
    b.hs 2f
    ldr s1, [x0, x3, lsl #2]
    fcmp s1, s0
    b.le 3f
    fmov s0, s1
    mov w2, w3
3:
    add x3, x3, #1
    b 1b
2:
    mov w0, w2
    ret
9:
    mov w0, #0
    ret

// llm_sample_topk(x0 = logits_f32, x1 = n, s0 = temp_f32, w2 = k, x3 = rng_ptr) -> w0 = token
// When temp <= 0 or k <= 1 falls back to exact greedy llm_argmax without modifying logits_f32.
.global llm_sample_topk
.type llm_sample_topk, @function
llm_sample_topk:
    fcmp s0, #0.0
    b.le llm_argmax
    cmp w2, #1
    b.le llm_argmax
    cmp x1, #128
    b.hi llm_argmax

    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp d8,  d9,  [sp, #-16]!
    sub sp, sp, #640                 // [0..511]=scaled copy, [512..639]=top_k (idx,prob) pairs

    mov x19, x0                      // logits
    mov x20, x1                      // n (<=128)
    fmov s8, s0                      // temp
    cmp w2, #16
    mov w9, #16
    csel w21, w2, w9, ls             // k = min(k, 16)
    cmp x21, x20
    csel x21, x21, x20, ls
    mov x22, x3                      // rng_ptr

    // Copy and scale buf[i] = logits[i] / temp
    mov x9, #0
1:
    cmp x9, x20
    b.hs 2f
    ldr s1, [x19, x9, lsl #2]
    fdiv s1, s1, s8
    str s1, [sp, x9, lsl #2]
    add x9, x9, #1
    b 1b
2:
    mov x0, sp
    mov x1, x20
    bl llm_softmax

    // Extract top-k entries and compute partial sum s8
    fmov s8, wzr
    add x10, sp, #512
    mov x11, #0                      // j = 0..k-1
3:
    cmp x11, x21
    b.hs 4f
    mov x0, sp
    mov x1, x20
    stp x10, x11, [sp, #-16]!
    bl llm_argmax
    ldp x10, x11, [sp], #16
    ldr s1, [sp, x0, lsl #2]         // prob
    fadd s8, s8, s1
    add x13, x10, x11, lsl #3
    str w0, [x13, #0]
    str s1, [x13, #4]
    movz w12, #0x0000
    movk w12, #0xBF80, lsl #16       // -1.0f
    str w12, [sp, x0, lsl #2]
    add x11, x11, #1
    b 3b
4:
    // Xorshift32 u in [0, 1) * total_p -> s0 threshold
    ldr w9, [x22]
    cbnz w9, 5f
    movz w9, #0xACE1
5:
    eor w9, w9, w9, lsl #13
    eor w9, w9, w9, lsr #17
    eor w9, w9, w9, lsl #5
    str w9, [x22]
    and w9, w9, #0xFFFFFF
    ucvtf s1, w9
    movz w12, #0x0000
    movk w12, #0x4B80, lsl #16       // 16777216.0f
    fmov s2, w12
    fdiv s1, s1, s2
    fmul s0, s1, s8                  // threshold

    fmov s3, wzr                     // cumulative
    mov x11, #0
    add x10, sp, #512
6:
    cmp x11, x21
    b.hs 7f
    add x13, x10, x11, lsl #3
    ldr s4, [x13, #4]
    fadd s3, s3, s4
    fcmp s3, s0
    b.hs 8f
    add x11, x11, #1
    b 6b
7:
    sub x11, x21, #1
8:
    add x13, x10, x11, lsl #3
    ldr w0, [x13, #0]

    add sp, sp, #640
    ldp d8,  d9,  [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
