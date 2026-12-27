// lib/ggml_neon/q4k_q6k.S — ARMv8.0-A Cortex-A53-safe Q4_K & Q6_K dot products.
// Exact GGML block layouts (verified in docs/llm/gguf-spec-notes.md):
//   Q4_K (144 B / 256 elems): f16 d (2) + f16 dmin (2) + scales[12] + qs[128]
//   Q6_K (210 B / 256 elems): ql[128] + qh[64] + i8 scales[16] + f16 d (2)
// Pure assembly, zero libm, zero syscalls, -march=armv8-a compatible.

.include "include/asm_macros.inc"

.section .text

// Helper: get_scale_min_k4(w0 = j (0..7), x1 = scales_ptr[12], x2 = &sc_u8, x3 = &m_u8)
// Matches GGML reference get_scale_min_k4 exactly.
.type get_scale_min_k4, @function
get_scale_min_k4:
    cmp w0, #4
    b.hs 1f
    ldrb w4, [x1, x0]
    and w4, w4, #63
    add w5, w0, #4
    ldrb w6, [x1, x5]
    and w6, w6, #63
    strb w4, [x2]
    strb w6, [x3]
    ret
1:
    add w5, w0, #4
    ldrb w4, [x1, x5]                // scales[j+4]
    sub w6, w0, #4
    ldrb w7, [x1, x6]                // scales[j-4]
    and w9, w4, #0x0F
    lsr w7, w7, #6
    orr w9, w9, w7, lsl #4           // sc
    lsr w10, w4, #4
    ldrb w11, [x1, x0]               // scales[j]
    lsr w11, w11, #6
    orr w10, w10, w11, lsl #4        // m
    strb w9, [x2]
    strb w10, [x3]
    ret

// ggml_vec_dot_q4_k_f32(x0 = q4_k_blocks, x1 = f32_vec, x2 = n_elems) -> s0
// n_elems must be a multiple of 256.
FUNC_BEGIN ggml_vec_dot_q4_k_f32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    sub sp, sp, #16                  // [sp]=sc, [sp+1]=m

    mov x19, x0                      // block ptr
    mov x20, x1                      // f32 ptr
    lsr x21, x2, #8                  // n_blocks = n_elems / 256
    fmov s16, wzr                    // total sum (callee-saved? no, caller-safe leaf? save below)
    stp d8, d9, [sp, #-16]!
    stp d10, d11, [sp, #-16]!
    fmov s8, wzr                     // total sum

q4k_blk_loop:
    cbz x21, q4k_done
    // Load f16 d (+0) and f16 dmin (+2) via ARMv8.0-A FCVTL
    ldrh w4, [x19, #0]
    ins v9.h[0], w4
    fcvtl v9.4s, v9.4h               // s9 = d
    ldrh w4, [x19, #2]
    ins v10.h[0], w4
    fcvtl v10.4s, v10.4h             // s10 = dmin

    add x22, x19, #4                 // scales[12]
    add x23, x19, #16                // qs[128]
    mov x24, #0                      // is = 0,2,4,6 (pair index -> j=0..3)

q4k_grp_loop:
    cmp x24, #4
    b.hs q4k_next_blk
    // sub-block 2*j (low nibbles) and 2*j+1 (high nibbles)
    lsl w25, w24, #1                 // is = 2 * j
    mov w0, w25
    mov x1, x22
    add x2, sp, #32                  // &sc (note +32 for d8-d11 push)
    add x3, sp, #33                  // &m
    bl get_scale_min_k4
    ldrb w4, [sp, #32]
    ucvtf s0, w4
    fmul s1, s9, s0                  // d1 = d * sc1
    ldrb w4, [sp, #33]
    ucvtf s0, w4
    fmul s2, s10, s0                 // m1 = dmin * m1

    add w0, w25, #1
    mov x1, x22
    add x2, sp, #32
    add x3, sp, #33
    bl get_scale_min_k4
    ldrb w4, [sp, #32]
    ucvtf s0, w4
    fmul s3, s9, s0                  // d2 = d * sc2
    ldrb w4, [sp, #33]
    ucvtf s0, w4
    fmul s4, s10, s0                 // m2 = dmin * m2

    // 32 bytes in qs at x23 + j*32 -> 64 f32 values at x20 + j*256
    lsl x26, x24, #5                 // j * 32
    add x9, x23, x26                 // q_ptr
    lsl x26, x24, #8                 // j * 256 bytes (64 floats)
    add x10, x20, x26                // y_ptr

    fmov s5, wzr                     // sum1 = dot(q_lo, y_lo)
    fmov s6, wzr                     // ysum1 = sum(y_lo)
    fmov s7, wzr                     // sum2 = dot(q_hi, y_hi)
    fmov s11, wzr                    // ysum2 = sum(y_hi)
    mov x11, #0
q4k_inner:
    ldrb w12, [x9, x11]
    and w13, w12, #0x0F              // low nibble
    lsr w14, w12, #4                 // high nibble
    ucvtf s12, w13
    ucvtf s13, w14
    ldr s14, [x10, x11, lsl #2]      // y[l]
    add x15, x11, #32
    ldr s15, [x10, x15, lsl #2]      // y[l + 32]
    fmadd s5, s12, s14, s5
    fadd s6, s6, s14
    fmadd s7, s13, s15, s7
    fadd s11, s11, s15
    add x11, x11, #1
    cmp x11, #32
    b.lo q4k_inner

    // acc += d1*sum1 - m1*ysum1 + d2*sum2 - m2*ysum2
    // AArch64 fmsub Sd,Sn,Sm,Sa = Sa - Sn*Sm (fnmsub would negate Sa!)
    fmadd s8, s1, s5, s8
    fmsub s8, s2, s6, s8
    fmadd s8, s3, s7, s8
    fmsub s8, s4, s11, s8

    add x24, x24, #1
    b q4k_grp_loop

q4k_next_blk:
    add x19, x19, #144
    add x20, x20, #1024              // 256 * 4 bytes
    sub x21, x21, #1
    b q4k_blk_loop

q4k_done:
    fmov s0, s8
    ldp d10, d11, [sp], #16
    ldp d8, d9, [sp], #16
    add sp, sp, #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ggml_vec_dot_q4_k_f32

// ggml_vec_dot_q6_k_f32(x0 = q6_k_blocks, x1 = f32_vec, x2 = n_elems) -> s0
// Block layout (210 B / 256 elems): ql[128] (+0), qh[64] (+128), i8 sc[16] (+192), f16 d (+208)
// Matches GGML reference dequantize_row_q6_K element ordering exactly.
FUNC_BEGIN ggml_vec_dot_q6_k_f32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp d8, d9, [sp, #-16]!
    mov x19, x0                      // block ptr
    mov x20, x1                      // f32 ptr
    lsr x2, x2, #8                   // n_blocks = n_elems / 256
    fmov s8, wzr                     // total sum

q6k_blk_loop:
    cbz x2, q6k_done
    ldrh w4, [x19, #208]
    ins v9.h[0], w4
    fcvtl v9.4s, v9.4h               // s9 = d

    add x3, x19, #0                  // ql
    add x4, x19, #128                // qh
    add x5, x19, #192                // sc (i8[16])
    mov x6, x20                      // y

    mov x7, #0                       // n = 0, 128 (two halves)
q6k_half_loop:
    cmp x7, #2
    b.hs q6k_next_blk
    mov x9, #0                       // l = 0..31
q6k_l_loop:
    cmp x9, #32
    b.hs q6k_next_half
    lsr x10, x9, #4                  // is = l / 16 (0 or 1)
    ldrb w11, [x3, x9]               // ql[l]
    add x12, x9, #32
    ldrb w12, [x3, x12]              // ql[l + 32]
    ldrb w13, [x4, x9]               // qh[l]

    // q1 = ((ql[l] & 0xF) | (((qh[l] >> 0) & 3) << 4)) - 32
    and w14, w11, #0x0F
    and w15, w13, #3
    orr w14, w14, w15, lsl #4
    sub w14, w14, #32
    ldrsb w15, [x5, x10]             // sc[is + 0]
    mul w14, w14, w15
    scvtf s0, w14
    ldr s1, [x6, x9, lsl #2]
    fmul s0, s0, s1
    fmadd s8, s0, s9, s8

    // q2 = ((ql[l+32] & 0xF) | (((qh[l] >> 2) & 3) << 4)) - 32
    and w14, w12, #0x0F
    ubfx w15, w13, #2, #2
    orr w14, w14, w15, lsl #4
    sub w14, w14, #32
    add x16, x10, #2
    ldrsb w15, [x5, x16]             // sc[is + 2]
    mul w14, w14, w15
    scvtf s0, w14
    add x16, x9, #32
    ldr s1, [x6, x16, lsl #2]
    fmul s0, s0, s1
    fmadd s8, s0, s9, s8

    // q3 = ((ql[l] >> 4) | (((qh[l] >> 4) & 3) << 4)) - 32
    lsr w14, w11, #4
    ubfx w15, w13, #4, #2
    orr w14, w14, w15, lsl #4
    sub w14, w14, #32
    add x16, x10, #4
    ldrsb w15, [x5, x16]             // sc[is + 4]
    mul w14, w14, w15
    scvtf s0, w14
    add x16, x9, #64
    ldr s1, [x6, x16, lsl #2]
    fmul s0, s0, s1
    fmadd s8, s0, s9, s8

    // q4 = ((ql[l+32] >> 4) | (((qh[l] >> 6) & 3) << 4)) - 32
    lsr w14, w12, #4
    ubfx w15, w13, #6, #2
    orr w14, w14, w15, lsl #4
    sub w14, w14, #32
    add x16, x10, #6
    ldrsb w15, [x5, x16]             // sc[is + 6]
    mul w14, w14, w15
    scvtf s0, w14
    add x16, x9, #96
    ldr s1, [x6, x16, lsl #2]
    fmul s0, s0, s1
    fmadd s8, s0, s9, s8

    add x9, x9, #1
    b q6k_l_loop

q6k_next_half:
    add x3, x3, #64
    add x4, x4, #32
    add x5, x5, #8
    add x6, x6, #512                 // 128 * 4 bytes
    add x7, x7, #1
    b q6k_half_loop

q6k_next_blk:
    add x19, x19, #210
    add x20, x20, #1024              // 256 * 4 bytes
    sub x2, x2, #1
    b q6k_blk_loop

q6k_done:
    fmov s0, s8
    ldp d8, d9, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ggml_vec_dot_q6_k_f32
