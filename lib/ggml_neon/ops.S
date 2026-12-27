// lib/ggml_neon/ops.S — Pure ARMv8.0-A transformer math primitives (no libm!).
// Provides:
//   ggml_exp_f32(s0) -> s0                  (range-reduced polynomial exp)
//   ggml_softmax_f32(x0=buf, x1=n)          (in-place stable softmax)
//   ggml_silu_f32(x0=out, x1=x, x2=n)       (Llama/Qwen2 SwiGLU activation)
//   ggml_matvec(x0=out, x1=W, x2=x, x3=n_in, x4=n_out, w5=ggml_type)
//   ggml_argmax_f32(x0=logits, x1=n) -> x0  (greedy token selection)

.include "include/asm_macros.inc"
.include "include/errno.inc"

.section .rodata
.balign 4
c_log2e:     .single 1.44269504
c_ln2:       .single 0.69314718
c_exp_c1:    .single 1.0
c_exp_c2:    .single 0.5
c_exp_c3:    .single 0.16666667
c_exp_c4:    .single 0.04166667
c_exp_c5:    .single 0.00833333
c_exp_lo:    .single -88.0
c_exp_hi:    .single 88.0
c_one:       .single 1.0

.section .text

// ggml_exp_f32(s0 = x) -> s0 = exp(x)
// Range reduction x = k*ln(2) + r, |r| <= ln(2)/2; degree-5 Horner on r.
FUNC_BEGIN ggml_exp_f32
    ADR_ABS x9, c_exp_lo
    ldr s1, [x9]
    fmax s0, s0, s1
    ADR_ABS x9, c_exp_hi
    ldr s1, [x9]
    fmin s0, s0, s1

    ADR_ABS x9, c_log2e
    ldr s1, [x9]
    fmul s2, s0, s1                  // x * log2(e)
    frintn s2, s2                    // k (rounded int as float)
    fcvtzs w10, s2                   // k (i32)

    ADR_ABS x9, c_ln2
    ldr s1, [x9]
    fmsub s3, s2, s1, s0             // r = x - k * ln(2)

    // p = 1 + r*(1 + r*(1/2 + r*(1/6 + r*(1/24 + r/120))))
    ADR_ABS x9, c_exp_c5
    ldr s4, [x9]
    ADR_ABS x9, c_exp_c4
    ldr s5, [x9]
    fmadd s4, s4, s3, s5
    ADR_ABS x9, c_exp_c3
    ldr s5, [x9]
    fmadd s4, s4, s3, s5
    ADR_ABS x9, c_exp_c2
    ldr s5, [x9]
    fmadd s4, s4, s3, s5
    ADR_ABS x9, c_exp_c1
    ldr s5, [x9]
    fmadd s4, s4, s3, s5
    fmadd s4, s4, s3, s5

    // multiply by 2^k via IEEE-754 exponent bias (k + 127) << 23
    add w10, w10, #127
    cmp w10, #0
    b.le 1f
    cmp w10, #255
    b.ge 2f
    lsl w10, w10, #23
    fmov s5, w10
    fmul s0, s4, s5
    ret
1:
    fmov s0, wzr
    ret
2:
    mov w10, #0x7F800000
    fmov s0, w10
    ret
FUNC_END ggml_exp_f32

// ggml_softmax_f32(x0 = buf, x1 = n) — in-place numerically stable softmax
FUNC_BEGIN ggml_softmax_f32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp d8, d9, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    cbz x20, sm_done

    // max pass
    ldr s8, [x19]
    mov x2, #1
1:
    cmp x2, x20
    b.hs 2f
    ldr s0, [x19, x2, lsl #2]
    fmax s8, s8, s0
    add x2, x2, #1
    b 1b
2:
    // exp & sum pass
    fmov s9, wzr
    mov x2, #0
3:
    cmp x2, x20
    b.hs 4f
    ldr s0, [x19, x2, lsl #2]
    fsub s0, s0, s8
    str x2, [sp, #-16]!
    bl ggml_exp_f32
    ldr x2, [sp], #16
    str s0, [x19, x2, lsl #2]
    fadd s9, s9, s0
    add x2, x2, #1
    b 3b
4:
    // normalize pass
    ADR_ABS x9, c_one
    ldr s1, [x9]
    fdiv s9, s1, s9                  // inv_sum
    mov x2, #0
5:
    cmp x2, x20
    b.hs sm_done
    ldr s0, [x19, x2, lsl #2]
    fmul s0, s0, s9
    str s0, [x19, x2, lsl #2]
    add x2, x2, #1
    b 5b
sm_done:
    ldp d8, d9, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ggml_softmax_f32

// ggml_silu_f32(x0 = out, x1 = x, x2 = n): out[i] = x[i] / (1 + exp(-x[i]))
FUNC_BEGIN ggml_silu_f32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:
    cmp x22, x21
    b.hs 2f
    ldr s0, [x20, x22, lsl #2]
    str s0, [sp, #-16]!
    fneg s0, s0
    bl ggml_exp_f32
    ldr s1, [sp], #16
    ADR_ABS x9, c_one
    ldr s2, [x9]
    fadd s0, s0, s2
    fdiv s0, s1, s0
    str s0, [x19, x22, lsl #2]
    add x22, x22, #1
    b 1b
2:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ggml_silu_f32

// ggml_matvec(x0 = out, x1 = W, x2 = x, x3 = n_in, x4 = n_out, w5 = ggml_type) -> w0
// Dispatches row-by-row through ggml_get_dot_kernel(w5).
FUNC_BEGIN ggml_matvec
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    mov x19, x0                      // out
    mov x20, x1                      // W row ptr
    mov x21, x2                      // x
    mov x22, x3                      // n_in
    mov x23, x4                      // n_out
    mov w24, w5                      // ggml_type

    mov w0, w24
    bl ggml_get_dot_kernel
    cbz x0, mv_err
    mov x25, x0                      // kernel fn

    mov w0, w24
    mov x1, x22
    bl gguf_tensor_byte_size
    cbz x0, mv_err
    mov x26, x0                      // row stride (bytes)

    mov x9, #0
mv_loop:
    cmp x9, x23
    b.hs mv_ok
    str x9, [sp, #-16]!
    mov x0, x20
    mov x1, x21
    mov x2, x22
    blr x25
    ldr x9, [sp], #16
    str s0, [x19, x9, lsl #2]
    add x20, x20, x26
    add x9, x9, #1
    b mv_loop

mv_ok:
    mov w0, #E_OK
    b mv_ret
mv_err:
    mov w0, #EINVAL
mv_ret:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ggml_matvec

// ggml_argmax_f32(x0 = logits, x1 = n) -> x0 = best index
FUNC_BEGIN ggml_argmax_f32
    cbz x1, 3f
    mov x2, #0                       // best_idx
    ldr s0, [x0]                     // best_val
    mov x3, #1
1:
    cmp x3, x1
    b.hs 2f
    ldr s1, [x0, x3, lsl #2]
    fcmp s1, s0
    b.le 4f
    fmov s0, s1
    mov x2, x3
4:
    add x3, x3, #1
    b 1b
2:
    mov x0, x2
    ret
3:
    mov x0, #0
    ret
FUNC_END ggml_argmax_f32
