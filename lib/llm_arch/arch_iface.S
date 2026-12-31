// lib/llm_arch/arch_iface.S — Model architecture vtable for Stoundi.
// Common forward-step contract shared by:
//   - gemma3  (Gemma-3 270M: QK-norm, pre/post norms, GeGLU, sliding window, tied emb)
//   - qwen2   (Qwen2.5 0.5B: GQA, SwiGLU, QKV bias)
//   - llama   (TinyLlama 1.1B: GQA, SwiGLU, RoPE)
//
// Each backend implements:
//   0x00 fn init(ctx, gguf_base, gguf_size, kv_desc, scratch_buf, scratch_bytes) -> w0
//   0x08 fn forward_step(ctx, token_id_u32, pos_u32, out_logits_f32) -> w0
//   0x10 fn get_info(ctx, out_arch_info) -> w0
//   0x18 u32 arch_id (1 = gemma3, 2 = qwen2, 3 = llama)
//   0x1C u32 flags   (bit0 = tied_emb, bit1 = qk_norm, bit2 = qkv_bias, bit3 = sliding_window)

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ LLM_ARCH_GEMMA3,          1
.equ LLM_ARCH_QWEN2,           2
.equ LLM_ARCH_LLAMA,           3

.equ LLM_FLAG_TIED_EMB,        (1 << 0)
.equ LLM_FLAG_QK_NORM,         (1 << 1)
.equ LLM_FLAG_QKV_BIAS,        (1 << 2)
.equ LLM_FLAG_SLIDING_WIN,     (1 << 3)

.equ ARCH_OPS_INIT_U64,        0x00
.equ ARCH_OPS_FORWARD_U64,     0x08
.equ ARCH_OPS_INFO_U64,        0x10
.equ ARCH_OPS_ID_U32,          0x18
.equ ARCH_OPS_FLAGS_U32,       0x1C
.equ ARCH_OPS_SIZE,            0x20

.section .rodata
.balign 4
arch_name_gemma3: .asciz "gemma3"
arch_name_qwen2:  .asciz "qwen2"
arch_name_llama:  .asciz "llama"

.section .text

// llm_arch_id_from_name(x0 = arch_cstr) -> w0 = LLM_ARCH_* or 0 if unknown
FUNC_BEGIN llm_arch_id_from_name
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0

    ADR_ABS x1, arch_name_gemma3
    bl lib_str_eq
    cbnz w0, 1f

    mov x0, x19
    ADR_ABS x1, arch_name_qwen2
    bl lib_str_eq
    cbnz w0, 2f

    mov x0, x19
    ADR_ABS x1, arch_name_llama
    bl lib_str_eq
    cbnz w0, 3f

    mov w0, #0
    b 9f
1:  mov w0, #LLM_ARCH_GEMMA3
    b 9f
2:  mov w0, #LLM_ARCH_QWEN2
    b 9f
3:  mov w0, #LLM_ARCH_LLAMA
9:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END llm_arch_id_from_name

// llm_arch_default_flags(w0 = LLM_ARCH_*) -> w0 = LLM_FLAG_* bitmask
FUNC_BEGIN llm_arch_default_flags
    cmp w0, #LLM_ARCH_GEMMA3
    b.eq 1f
    cmp w0, #LLM_ARCH_QWEN2
    b.eq 2f
    cmp w0, #LLM_ARCH_LLAMA
    b.eq 3f
    mov w0, #0
    ret
1:  mov w0, #(LLM_FLAG_TIED_EMB | LLM_FLAG_QK_NORM | LLM_FLAG_SLIDING_WIN)
    ret
2:  mov w0, #LLM_FLAG_QKV_BIAS
    ret
3:  mov w0, #0
    ret
FUNC_END llm_arch_default_flags

// llm_arch_forward(x0 = arch_ops*, x1 = ctx, w2 = tok, w3 = pos, x4 = logits) -> w0
FUNC_BEGIN llm_arch_forward
    ldr x9, [x0, #ARCH_OPS_FORWARD_U64]
    cbz x9, 1f
    mov x0, x1
    mov w1, w2
    mov w2, w3
    mov x3, x4
    br x9
1:
    mov w0, #ENOSYS
    ret
FUNC_END llm_arch_forward
