// tests/harnesses/test_ggml_full.S — Tests Q4_K, Q6_K, exp, softmax, SiLU,
// ggml_matvec, KV cache (sliding window), sampler, and gguf_load_into_arena.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/gguf_abi.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
vec_y:
    .zero 1024                       // 256 f32
vec_out:
    .zero 64
q4k_blk:
    .zero 144                        // 1 Q4_K block (256 elems)
q6k_blk:
    .zero 216                        // 1 Q6_K block (210 B, padded)
kv_desc:
    .zero 32
kv_buf:
    .zero 8192
arena_buf:
    .zero 4096
out_nt:
    .zero 8
out_data:
    .zero 8
rng_state:
    .zero 8

.section .rodata
.balign 8
tiny_gguf_start:
    .incbin "build/tiny_fixture.gguf"
tiny_gguf_end:
.balign 4
eps_tol:  .single 0.01
val_two:  .single 2.0
msg_pass: .asciz "GGML_FULL_TEST: PASS\r\n"
msg_fail: .asciz "GGML_FULL_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // Enable FP/NEON at EL1
    mrs x0, cpacr_el1
    orr x0, x0, #(3 << 20)
    msr cpacr_el1, x0
    isb

    // Fill vec_y[0..255] = 1.0f
    ADR_ABS x0, vec_y
    fmov s10, #1.0
    mov x1, #0
1:
    str s10, [x0, x1, lsl #2]
    add x1, x1, #1
    cmp x1, #256
    b.lo 1b

    // 1. Q4_K: d=1.0 (0x3C00), dmin=0, scales[0..3]=1, scales[4..7]=0,
    //    scales[8..11]=0x11 (so high nibbles get sc=1 too), qs[i]=0x33 (lo=3, hi=3)
    //    Wait: check get_scale_min_k4 for j=4..7:
    //      sc = (scales[j+4] & 0xF) | ((scales[j-4] >> 6) << 4)
    //    Set scales[0..3]=1, scales[4..7]=0, scales[8..11]=1 => sc[0..7]=1, m[0..7]=0!
    //    With qs=0x33 (all 3s), sum = 256 * 3 * 1.0 = 768.0
    ADR_ABS x0, q4k_blk
    mov w1, #0x3C00                  // d = 1.0
    strh w1, [x0, #0]
    strh wzr, [x0, #2]               // dmin = 0.0
    mov w2, #1
    strb w2, [x0, #4]
    strb w2, [x0, #5]
    strb w2, [x0, #6]
    strb w2, [x0, #7]
    strb wzr, [x0, #8]
    strb wzr, [x0, #9]
    strb wzr, [x0, #10]
    strb wzr, [x0, #11]
    strb w2, [x0, #12]
    strb w2, [x0, #13]
    strb w2, [x0, #14]
    strb w2, [x0, #15]
    add x3, x0, #16
    mov w2, #0x33
    mov x4, #128
2:
    strb w2, [x3], #1
    subs x4, x4, #1
    b.ne 2b

    ADR_ABS x0, q4k_blk
    ADR_ABS x1, vec_y
    mov x2, #256
    bl ggml_vec_dot_q4_k_f32
    mov w2, #768
    scvtf s1, w2
    mov w19, #1
    fcmp s0, s1
    mov w19, #1
    b.ne fail

    // 2. Q6_K: d=1.0 (+208), sc[0..15]=1 (+192), qh=0 (+128), ql=0x22 (+0)
    //    Each q = 2 - 32 = -30 -> 256 * (-30) * 1 * 1.0 = -7680.0
    ADR_ABS x0, q6k_blk
    mov w2, #0x22
    mov x4, #128
3:
    strb w2, [x0], #1
    subs x4, x4, #1
    b.ne 3b
    mov x4, #64
4:
    strb wzr, [x0], #1
    subs x4, x4, #1
    b.ne 4b
    mov w2, #1
    mov x4, #16
5:
    strb w2, [x0], #1
    subs x4, x4, #1
    b.ne 5b
    mov w1, #0x3C00
    strh w1, [x0]                    // d = 1.0

    ADR_ABS x0, q6k_blk
    ADR_ABS x1, vec_y
    mov x2, #256
    bl ggml_vec_dot_q6_k_f32
    mov w2, #-7680
    scvtf s1, w2
    mov w19, #1
    fcmp s0, s1
    mov w19, #2
    b.ne fail

    // 3. ggml_exp_f32(0.0) == 1.0
    fmov s0, wzr
    bl ggml_exp_f32
    fmov s1, #1.0
    fsub s0, s0, s1
    fabs s0, s0
    ADR_ABS x9, eps_tol
    ldr s2, [x9]
    fcmp s0, s2
    mov w19, #3
    b.hi fail

    // 4. ggml_softmax_f32([1.0, 1.0, 1.0, 1.0]) => each ~0.25
    ADR_ABS x0, vec_out
    fmov s1, #1.0
    str s1, [x0, #0]
    str s1, [x0, #4]
    str s1, [x0, #8]
    str s1, [x0, #12]
    mov x1, #4
    bl ggml_softmax_f32
    ADR_ABS x0, vec_out
    ldr s0, [x0, #0]
    fmov s1, #0.25
    fsub s0, s0, s1
    fabs s0, s0
    ADR_ABS x9, eps_tol
    ldr s2, [x9]
    fcmp s0, s2
    mov w19, #4
    b.hi fail

    // 5. ggml_matvec with Q4_K (1 output row of 256) == 768.0
    ADR_ABS x0, vec_out
    ADR_ABS x1, q4k_blk
    ADR_ABS x2, vec_y
    mov x3, #256
    mov x4, #1
    mov w5, #GGML_TYPE_Q4_K
    bl ggml_matvec
    mov w19, #5
    cbnz w0, fail
    ADR_ABS x0, vec_out
    ldr s0, [x0]
    mov w2, #768
    scvtf s1, w2
    mov w19, #1
    fcmp s0, s1
    mov w19, #6
    b.ne fail

    // 6. ggml_kv_init with sliding window=4 wraps pos=5 -> slot 1
    ADR_ABS x0, kv_desc
    ADR_ABS x1, kv_buf
    mov x2, #8192
    mov w3, #2                       // layers
    mov w4, #16                      // max_seq
    mov w5, #8                       // kv_dim
    mov w6, #4                       // sliding_window
    bl ggml_kv_init
    mov w19, #7
    cbnz w0, fail
    ADR_ABS x0, kv_desc
    mov w1, #0
    mov w2, #1
    mov w3, #0
    bl ggml_kv_slot_ptr
    mov x19, x0
    ADR_ABS x0, kv_desc
    mov w1, #0
    mov w2, #5                       // 5 % 4 == 1
    mov w3, #0
    bl ggml_kv_slot_ptr
    cmp x0, x19
    mov w19, #8
    b.ne fail

    // 7. ggml_sample_token greedy picks max index (2)
    ADR_ABS x0, vec_out
    fmov s1, #1.0
    str s1, [x0, #0]
    str s1, [x0, #4]
    ADR_ABS x9, val_two
    ldr s2, [x9]
    str s2, [x0, #8]
    str s1, [x0, #12]
    mov x1, #4
    fmov s0, wzr
    mov x2, #0
    bl ggml_sample_token
    cmp x0, #2
    mov w19, #9
    b.ne fail

    // 8. gguf_load_into_arena via gguf_mem_read_at callback
    ADR_ABS x0, gguf_mem_read_at
    ADR_ABS x1, tiny_gguf_start
    ADR_ABS x2, tiny_gguf_end
    sub x2, x2, x1
    ADR_ABS x3, arena_buf
    mov x4, #4096
    ADR_ABS x5, out_nt
    ADR_ABS x6, out_data
    bl gguf_load_into_arena
    mov w19, #10
    cbnz w0, fail
    ADR_ABS x5, out_nt
    ldr x7, [x5]
    cmp x7, #5
    mov w19, #11
    b.ne fail

    ADR_ABS x0, msg_pass
    bl put_str
halt:
    wfe
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl put_str
    LOAD32 x1, PL011_BASE
    add w19, w19, #'0'
    str w19, [x1]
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
