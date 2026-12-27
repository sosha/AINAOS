// lib/tokenizer/vocab_lookup.S — Longest-match prefix tokenizer for GGUF vocabs.
// Works on any table of (token_id_u32, len_u16, bytes[]) entries so real
// Gemma-3/TinyLlama SentencePiece and Qwen2.5 byte-BPE vocab arrays share one
// pure, zero-dependency greedy longest-match encoder with byte fallback.
//
// Compact entry layout (16 bytes header + inline NUL string ptr):
//   0x00 u64 str_ptr
//   0x08 u32 len
//   0x0C u32 token_id

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ VOC_OFF_STR_PTR_U64,  0x00
.equ VOC_OFF_LEN_U32,      0x08
.equ VOC_OFF_ID_U32,       0x0C
.equ VOC_ENTRY_SIZE,       16

.section .text

// internal: prefix_match(x0 = text, w1 = rem, x2 = tok_str, w3 = tok_len) -> w0 = 1/0
.type prefix_match, @function
prefix_match:
    cmp w3, w1
    b.hi 2f
    mov w4, #0
1:
    cmp w4, w3
    b.hs 3f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 2f
    add w4, w4, #1
    b 1b
3:
    mov w0, #1
    ret
2:
    mov w0, #0
    ret

// tok_vocab_encode(x0 = vocab_entries, w1 = n_entries,
//                  x2 = text_ptr, w3 = text_len,
//                  x4 = out_ids_u32, w5 = max_ids, w6 = byte_fallback_base) -> x0 = token_count
// At each position picks the longest matching vocab entry; if none matches,
// emits (byte_fallback_base + byte) and advances by 1 byte.
FUNC_BEGIN tok_vocab_encode
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // vocab table
    mov w20, w1                      // n_entries
    mov x21, x2                      // text
    mov w22, w3                      // text_len
    mov x23, x4                      // out_ids
    mov w24, w5                      // max_ids
    mov w25, w6                      // byte_fallback_base
    mov w26, #0                      // pos
    mov w27, #0                      // out_count

ve_outer:
    cmp w26, w22
    b.hs ve_done
    cmp w27, w24
    b.hs ve_done

    sub w28, w22, w26                // remaining bytes
    mov w9, #0                       // best_len = 0
    mov w10, #0                      // best_id = 0
    mov w11, #0                      // i = 0

ve_scan:
    cmp w11, w20
    b.hs ve_emit
    lsl x12, x11, #4                 // i * 16
    add x12, x19, x12
    ldr w13, [x12, #VOC_OFF_LEN_U32]
    cmp w13, w9
    b.ls ve_next                     // not longer than current best
    ldr x14, [x12, #VOC_OFF_STR_PTR_U64]
    ldr w15, [x12, #VOC_OFF_ID_U32]
    // Save temporaries across leaf call (prefix_match uses w4-w6)
    add x0, x21, x26
    mov w1, w28
    mov x2, x14
    mov w3, w13
    str x9, [sp, #-16]!
    str x10, [sp, #-16]!
    str x11, [sp, #-16]!
    str x13, [sp, #-16]!
    str x15, [sp, #-16]!
    bl prefix_match
    ldr x15, [sp], #16
    ldr x13, [sp], #16
    ldr x11, [sp], #16
    ldr x10, [sp], #16
    ldr x9, [sp], #16
    cbz w0, ve_next
    mov w9, w13                      // new best_len
    mov w10, w15                     // new best_id
ve_next:
    add w11, w11, #1
    b ve_scan

ve_emit:
    cbnz w9, ve_matched
    // Byte fallback
    ldrb w12, [x21, x26]
    add w10, w25, w12
    mov w9, #1
ve_matched:
    str w10, [x23, x27, lsl #2]
    add w27, w27, #1
    add w26, w26, w9
    b ve_outer

ve_done:
    mov x0, x27
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END tok_vocab_encode
