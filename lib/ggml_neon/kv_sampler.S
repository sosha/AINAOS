// lib/ggml_neon/kv_sampler.S — KV cache manager & token sampler for Stoundi.
// Pure ARMv8.0-A assembly, zero OS dependencies.
// Supports Gemma-3 sliding-window attention (ring indexing mod window_size).

.include "include/asm_macros.inc"
.include "include/errno.inc"

// KV cache descriptor (40 bytes, naturally aligned)
.equ KV_OFF_BASE_PTR_U64,   0x00
.equ KV_OFF_N_LAYERS_U32,   0x08
.equ KV_OFF_MAX_SEQ_U32,    0x0C
.equ KV_OFF_KV_DIM_U32,     0x10     // head_count_kv * key_length (floats)
.equ KV_OFF_WINDOW_U32,     0x14     // 0 = full attention, >0 = sliding window
.equ KV_OFF_TOTAL_BYTES_U64,0x18
.equ KV_DESC_SIZE,          0x20

.section .text

// ggml_kv_init(x0 = desc, x1 = arena_buf, x2 = arena_bytes,
//              w3 = n_layers, w4 = max_seq, w5 = kv_dim, w6 = sliding_window) -> w0
// Computes required K+V bytes (2 * n_layers * slots * kv_dim * 4) and rejects overflow.
FUNC_BEGIN ggml_kv_init
    // slots = (sliding_window != 0 && sliding_window < max_seq) ? sliding_window : max_seq
    cbz w6, 1f
    cmp w6, w4
    csel w7, w6, w4, lo
    b 2f
1:
    mov w7, w4
2:
    umull x9, w3, w7                 // n_layers * slots
    mov x10, x5                      // kv_dim
    mul x9, x9, x10                  // * kv_dim
    lsl x9, x9, #3                   // * 4 bytes * 2 (K and V)
    cmp x9, x2
    b.hi 3f                          // ENOMEM

    str x1, [x0, #KV_OFF_BASE_PTR_U64]
    str w3, [x0, #KV_OFF_N_LAYERS_U32]
    str w7, [x0, #KV_OFF_MAX_SEQ_U32]
    str w5, [x0, #KV_OFF_KV_DIM_U32]
    str w6, [x0, #KV_OFF_WINDOW_U32]
    str x9, [x0, #KV_OFF_TOTAL_BYTES_U64]
    mov w0, #E_OK
    ret
3:
    mov w0, #ENOMEM
    ret
FUNC_END ggml_kv_init

// ggml_kv_slot_ptr(x0 = desc, w1 = layer, w2 = pos, w3 = is_v (0=K, 1=V)) -> x0 = f32*
// Wraps pos modulo max_seq (enables Gemma-3 sliding window with fixed memory).
FUNC_BEGIN ggml_kv_slot_ptr
    ldr x4, [x0, #KV_OFF_BASE_PTR_U64]
    ldr w5, [x0, #KV_OFF_N_LAYERS_U32]
    ldr w6, [x0, #KV_OFF_MAX_SEQ_U32]
    ldr w7, [x0, #KV_OFF_KV_DIM_U32]

    // slot = pos % max_seq
    udiv w9, w2, w6
    msub w9, w9, w6, w2

    // plane_idx = is_v * n_layers + layer
    mul w10, w3, w5
    add w10, w10, w1

    // offset_floats = (plane_idx * max_seq + slot) * kv_dim
    umull x11, w10, w6
    add x11, x11, x9
    mul x11, x11, x7
    add x0, x4, x11, lsl #2
    ret
FUNC_END ggml_kv_slot_ptr

// ggml_rng_u32(x0 = state_ptr) -> w0 = xorshift32 next value
FUNC_BEGIN ggml_rng_u32
    ldr w1, [x0]
    cbnz w1, 1f
    mov w1, #0x9E37
    movk w1, #0x79B9, lsl #16        // avoid zero lock-up
1:
    eor w1, w1, w1, lsl #13
    eor w1, w1, w1, lsr #17
    eor w1, w1, w1, lsl #5
    str w1, [x0]
    mov w0, w1
    ret
FUNC_END ggml_rng_u32

// ggml_sample_token(x0 = logits, x1 = n, s0 = temp, x2 = rng_state_ptr) -> x0 = token_id
// temp <= 0 uses greedy argmax; temp > 0 scales by 1/temp, applies softmax, samples CDF.
FUNC_BEGIN ggml_sample_token
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                      // logits
    mov x20, x1                      // n
    mov x21, x2                      // rng_ptr

    fcmp s0, #0.0
    b.le st_greedy
    cbz x21, st_greedy

    // scale logits in-place by 1/temp
    mov w3, #1
    scvtf s1, w3
    fdiv s1, s1, s0
    mov x4, #0
1:
    cmp x4, x20
    b.hs 2f
    ldr s2, [x19, x4, lsl #2]
    fmul s2, s2, s1
    str s2, [x19, x4, lsl #2]
    add x4, x4, #1
    b 1b
2:
    mov x0, x19
    mov x1, x20
    bl ggml_softmax_f32

    // u = (rng() >> 8) / 16777216.0  in [0, 1)
    mov x0, x21
    bl ggml_rng_u32
    lsr w0, w0, #8
    ucvtf s2, w0
    mov w3, #0x01000000
    ucvtf s3, w3
    fdiv s2, s2, s3                  // u in [0, 1)

    fmov s4, wzr                     // cdf = 0
    mov x4, #0
3:
    cmp x4, x20
    b.hs st_last
    ldr s5, [x19, x4, lsl #2]
    fadd s4, s4, s5
    fcmp s4, s2
    b.ge st_pick
    add x4, x4, #1
    b 3b
st_last:
    sub x4, x20, #1
st_pick:
    mov x0, x4
    b st_ret

st_greedy:
    mov x0, x19
    mov x1, x20
    bl ggml_argmax_f32
st_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ggml_sample_token
