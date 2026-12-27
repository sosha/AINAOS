// lib/tokenizer/tok.S — Modular tokenizer interface & byte/word BPE fallback.
// Supports both:
//   - Embedded tiny tokenizer (byte-level ASCII/UTF-8 tokens for fallback GGUF)
//   - GGUF metadata-backed tokenizer vtable (SentencePiece for Gemma-3/TinyLlama,
//     byte-level BPE for Qwen2.5).
//
// Interface struct tok_ops (32 bytes, naturally aligned):
//   0x00 fn encode(ctx, utf8_ptr, len, out_ids_u32, max_ids) -> x0 = count / -errno
//   0x08 fn decode(ctx, token_id_u32, out_utf8, cap) -> x0 = bytes / -errno
//   0x10 u32 bos_id
//   0x14 u32 eos_id
//   0x18 u32 vocab_size
//   0x1C u32 kind (0 = byte fallback, 1 = SentencePiece BPE, 2 = byte BPE)

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ TOK_OFF_ENCODE_U64,   0x00
.equ TOK_OFF_DECODE_U64,   0x08
.equ TOK_OFF_BOS_U32,      0x10
.equ TOK_OFF_EOS_U32,      0x14
.equ TOK_OFF_VOCAB_U32,    0x18
.equ TOK_OFF_KIND_U32,     0x1C
.equ TOK_SIZE,             0x20

.section .text

// tok_byte_encode(x0 = ctx, x1 = utf8_ptr, x2 = len, x3 = out_ids_u32, x4 = max_ids) -> x0 = count
FUNC_BEGIN tok_byte_encode
    cmp x2, x4
    csel x5, x2, x4, lo
    mov x6, #0
1:
    cmp x6, x5
    b.hs 2f
    ldrb w7, [x1, x6]
    str w7, [x3, x6, lsl #2]
    add x6, x6, #1
    b 1b
2:
    mov x0, x5
    ret
FUNC_END tok_byte_encode

// tok_byte_decode(x0 = ctx, w1 = token_id, x2 = out_utf8, x3 = cap) -> x0 = bytes / -errno
FUNC_BEGIN tok_byte_decode
    cbz x3, 1f
    and w1, w1, #0xFF
    strb w1, [x2]
    cmp x3, #1
    b.ls 2f
    strb wzr, [x2, #1]
2:
    mov x0, #1
    ret
1:
    mov w0, #EINVAL
    ret
FUNC_END tok_byte_decode

// tok_encode(x0 = tok_ops*, x1 = ctx, x2 = utf8, x3 = len, x4 = out_ids, x5 = max_ids) -> x0
FUNC_BEGIN tok_encode
    ldr x9, [x0, #TOK_OFF_ENCODE_U64]
    cbz x9, 1f
    mov x0, x1
    mov x1, x2
    mov x2, x3
    mov x3, x4
    mov x4, x5
    br x9
1:
    mov w0, #ENOSYS
    ret
FUNC_END tok_encode

// tok_decode(x0 = tok_ops*, x1 = ctx, w2 = id, x3 = out, x4 = cap) -> x0
FUNC_BEGIN tok_decode
    ldr x9, [x0, #TOK_OFF_DECODE_U64]
    cbz x9, 1f
    mov x0, x1
    mov w1, w2
    mov x2, x3
    mov x3, x4
    br x9
1:
    mov w0, #ENOSYS
    ret
FUNC_END tok_decode
