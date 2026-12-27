// lib/llm_arch/chat_tmpl.S — Per-model chat turn prompt formatter for Stoundi.
// Supports the 3 real target architectures (docs/llm/gguf-spec-notes.md):
//   LLM_ARCH_GEMMA3 (1): "<start_of_turn>user\n{msg}<end_of_turn>\n<start_of_turn>model\n"
//   LLM_ARCH_QWEN2  (2): "<|im_start|>user\n{msg}<|im_end|>\n<|im_start|>assistant\n"
//   LLM_ARCH_LLAMA  (3): "<|user|>\n{msg}</s>\n<|assistant|>\n"
// Zero OS deps, strictly bounded output buffer, always NUL-terminated.

.include "include/asm_macros.inc"
.include "include/errno.inc"

.section .rodata
.balign 4
g3_pre:  .asciz "<start_of_turn>user\n"
g3_post: .asciz "<end_of_turn>\n<start_of_turn>model\n"
qw_pre:  .asciz "<|im_start|>user\n"
qw_post: .asciz "<|im_end|>\n<|im_start|>assistant\n"
ll_pre:  .asciz "<|user|>\n"
ll_post: .asciz "</s>\n<|assistant|>\n"

.section .text

// internal: append_cstr(x0=dst, x1=pos, x2=cap, x3=src) -> x0 = new_pos
.type append_cstr, @function
append_cstr:
    cbz x2, 3f
    sub x4, x2, #1                   // leave room for NUL
1:
    cmp x1, x4
    b.hs 2f
    ldrb w5, [x3], #1
    cbz w5, 2f
    strb w5, [x0, x1]
    add x1, x1, #1
    b 1b
2:
    strb wzr, [x0, x1]
    mov x0, x1
    ret
3:
    mov x0, #0
    ret

// llm_format_chat_prompt(w0 = arch_id (1=gemma3, 2=qwen2, 3=llama),
//                        x1 = user_msg_cstr, x2 = out_buf, x3 = cap) -> x0 = len / -errno
FUNC_BEGIN llm_format_chat_prompt
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x1                      // user_msg
    mov x20, x2                      // out_buf
    mov x21, x3                      // cap
    cbz x21, fc_einval

    cmp w0, #1
    b.eq fc_gemma3
    cmp w0, #2
    b.eq fc_qwen2
    cmp w0, #3
    b.eq fc_llama
    b fc_einval

fc_gemma3:
    ADR_ABS x22, g3_pre
    ADR_ABS x23, g3_post
    b fc_build
fc_qwen2:
    ADR_ABS x22, qw_pre
    ADR_ABS x23, qw_post
    b fc_build
fc_llama:
    ADR_ABS x22, ll_pre
    ADR_ABS x23, ll_post

fc_build:
    mov x0, x20
    mov x1, #0
    mov x2, x21
    mov x3, x22
    bl append_cstr
    mov x24, x0

    mov x0, x20
    mov x1, x24
    mov x2, x21
    mov x3, x19
    bl append_cstr
    mov x24, x0

    mov x0, x20
    mov x1, x24
    mov x2, x21
    mov x3, x23
    bl append_cstr
    b fc_ret

fc_einval:
    mov x0, #EINVAL
fc_ret:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END llm_format_chat_prompt
