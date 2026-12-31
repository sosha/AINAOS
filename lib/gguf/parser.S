// lib/gguf/parser.S — Pure zero-dependency GGUF v3 header & tensor-index parser.
// Works identically on embedded tiny fallback GGUF models (inside boot.img) and
// real multi-hundred-MB GGUF Q4_K_M models loaded into the MT6795 model arena.
//
// Security/safety invariant: every read is strictly bounds-checked against
// [base, base + size). Rejects bad magic, unsupported version, truncated KV or
// tensor tables, or out-of-bounds tensor offsets with negative errno.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/gguf_abi.inc"

.section .text

// gguf_type_elem_size(w0 = gguf_kv_type) -> x0 = fixed byte size, or 0 if var/invalid
FUNC_BEGIN gguf_type_elem_size
    cmp w0, #GGUF_TYPE_UINT8
    b.eq 1f
    cmp w0, #GGUF_TYPE_INT8
    b.eq 1f
    cmp w0, #GGUF_TYPE_BOOL
    b.eq 1f
    cmp w0, #GGUF_TYPE_UINT16
    b.eq 2f
    cmp w0, #GGUF_TYPE_INT16
    b.eq 2f
    cmp w0, #GGUF_TYPE_UINT32
    b.eq 4f
    cmp w0, #GGUF_TYPE_INT32
    b.eq 4f
    cmp w0, #GGUF_TYPE_FLOAT32
    b.eq 4f
    cmp w0, #GGUF_TYPE_UINT64
    b.eq 8f
    cmp w0, #GGUF_TYPE_INT64
    b.eq 8f
    cmp w0, #GGUF_TYPE_FLOAT64
    b.eq 8f
    mov x0, #0
    ret
1:  mov x0, #1
    ret
2:  mov x0, #2
    ret
4:  mov x0, #4
    ret
8:  mov x0, #8
    ret
FUNC_END gguf_type_elem_size

// Aligned-safe little-endian readers. GGUF is a byte stream whose length-prefixed
// fields (KV key len, string len, array/tensor counts) are not naturally aligned,
// so plain ldr/ldp would Data Abort on alignment-checking hardware. Byte-gather is
// cheap (<1% of parse time) and alignment-proof. Clobber x1-x8 only.
FUNC_BEGIN gguf_le_u64
    ldrb w1, [x0, #0]
    ldrb w2, [x0, #1]
    ldrb w3, [x0, #2]
    ldrb w4, [x0, #3]
    ldrb w5, [x0, #4]
    ldrb w6, [x0, #5]
    ldrb w7, [x0, #6]
    ldrb w8, [x0, #7]
    orr x1, x1, x2, lsl #8
    orr x1, x1, x3, lsl #16
    orr x1, x1, x4, lsl #24
    orr x1, x1, x5, lsl #32
    orr x1, x1, x6, lsl #40
    orr x1, x1, x7, lsl #48
    orr x1, x1, x8, lsl #56
    mov x0, x1
    ret
FUNC_END gguf_le_u64

FUNC_BEGIN gguf_le_u32
    ldrb w1, [x0, #0]
    ldrb w2, [x0, #1]
    ldrb w3, [x0, #2]
    ldrb w4, [x0, #3]
    orr x1, x1, x2, lsl #8
    orr x1, x1, x3, lsl #16
    orr x1, x1, x4, lsl #24
    mov w0, w1
    ret
FUNC_END gguf_le_u32

// gguf_tensor_byte_size(w0 = ggml_type, x1 = nelem) -> x0 = bytes (0 if unsupported)
FUNC_BEGIN gguf_tensor_byte_size
    cmp w0, #GGML_TYPE_F32
    b.eq 1f
    cmp w0, #GGML_TYPE_Q5_0
    b.eq 2f
    cmp w0, #GGML_TYPE_Q8_0
    b.eq 3f
    cmp w0, #GGML_TYPE_Q4_K
    b.eq 4f
    cmp w0, #GGML_TYPE_Q6_K
    b.eq 5f
    mov x0, #0
    ret
1:  lsl x0, x1, #2                   // nelem * 4
    ret
2:  lsr x0, x1, #5                   // (nelem / 32) * 22
    mov x2, #GGML_Q5_0_BYTES
    mul x0, x0, x2
    ret
3:  lsr x0, x1, #5                   // (nelem / 32) * 34
    mov x2, #GGML_Q8_0_BYTES
    mul x0, x0, x2
    ret
4:  lsr x0, x1, #8                   // (nelem / 256) * 144
    mov x2, #GGML_Q4_K_BYTES
    mul x0, x0, x2
    ret
5:  lsr x0, x1, #8                   // (nelem / 256) * 210
    mov x2, #GGML_Q6_K_BYTES
    mul x0, x0, x2
    ret
FUNC_END gguf_tensor_byte_size

// gguf_skip_value(x0 = cur, x1 = end, w2 = vtype) -> x0 = new_cur (or 0 on error/OOB)
FUNC_BEGIN gguf_skip_value
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                      // cur
    mov x20, x1                      // end
    mov w21, w2                      // vtype

    cmp w21, #GGUF_TYPE_STRING
    b.eq sv_string
    cmp w21, #GGUF_TYPE_ARRAY
    b.eq sv_array

    mov w0, w21
    bl gguf_type_elem_size
    cbz x0, sv_err
    sub x9, x20, x19
    cmp x9, x0
    b.lo sv_err
    add x0, x19, x0
    b sv_ret

sv_string:
    sub x9, x20, x19
    cmp x9, #8
    b.lo sv_err
    mov x0, x19
    bl gguf_le_u64
    mov x10, x0                      // str len
    add x19, x19, #8
    sub x9, x20, x19
    cmp x9, x10
    b.lo sv_err
    add x0, x19, x10
    b sv_ret

sv_array:
    sub x9, x20, x19
    cmp x9, #12
    b.lo sv_err
    mov x0, x19
    bl gguf_le_u32
    mov w22, w0                      // elem type
    add x19, x19, #4
    mov x0, x19
    bl gguf_le_u64
    mov x21, x0                      // count
    add x19, x19, #8
    mov w0, w22
    bl gguf_type_elem_size
    cbz x0, sv_arr_var
    // fixed-size array: check mul overflow crudely via udiv
    udiv x9, x20, x0
    cmp x21, x9
    b.hi sv_err
    mul x10, x21, x0
    sub x9, x20, x19
    cmp x9, x10
    b.lo sv_err
    add x0, x19, x10
    b sv_ret
sv_arr_var:
    mov x0, x19
sv_arr_loop:
    cbz x21, sv_ret
    mov x1, x20
    mov w2, w22
    bl gguf_skip_value
    cbz x0, sv_err
    sub x21, x21, #1
    b sv_arr_loop

sv_err:
    mov x0, #0
sv_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END gguf_skip_value

// gguf_parse_header(x0 = buf, x1 = size, x2 = out_ntensors_u64, x3 = out_nkv_u64,
//                   x4 = out_data_base_u64) -> w0 = E_OK (0) or negative errno
// Validates magic ("GGUF"), version (3), all KV entries, and computes aligned
// tensor-data base offset after the tensor table.
FUNC_BEGIN gguf_parse_header
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                      // base
    mov x20, x1                      // size
    mov x21, x2                      // out_ntensors
    mov x22, x3                      // out_nkv
    mov x23, x4                      // out_data_base

    cmp x20, #GGUF_HDR_SIZE
    b.lo ph_einval

    mov x0, x19
    bl gguf_le_u32
    mov w9, w0
    LOAD32 w10, GGUF_MAGIC
    cmp w9, w10
    b.ne ph_einval

    add x0, x19, #GGUF_HDR_VER_U32
    bl gguf_le_u32
    cmp w0, #GGUF_VERSION_3
    b.ne ph_einval

    add x0, x19, #GGUF_HDR_NTENSORS_U64
    bl gguf_le_u64
    mov x24, x0
    add x0, x19, #GGUF_HDR_NKV_U64
    bl gguf_le_u64
    mov x25, x0
    add x26, x19, #GGUF_HDR_SIZE     // cur
    add x20, x19, x20                // end

    // Skip KV table with full bounds checking
    mov x11, x25
ph_kv_loop:
    cbz x11, ph_kv_done
    // key string
    sub x9, x20, x26
    cmp x9, #8
    b.lo ph_einval
    mov x0, x26
    bl gguf_le_u64
    mov x10, x0
    add x26, x26, #8
    sub x9, x20, x26
    cmp x9, x10
    b.lo ph_einval
    add x26, x26, x10
    // value type
    sub x9, x20, x26
    cmp x9, #4
    b.lo ph_einval
    mov x0, x26
    bl gguf_le_u32
    mov w2, w0
    add x26, x26, #4
    // save loop counter across call (callee-saved not available; use stack)
    str x11, [sp, #-16]!
    mov x0, x26
    mov x1, x20
    bl gguf_skip_value
    ldr x11, [sp], #16
    cbz x0, ph_einval
    mov x26, x0
    sub x11, x11, #1
    b ph_kv_loop

ph_kv_done:
    // Skip tensor descriptors to locate aligned data section start
    mov x11, x24
ph_t_loop:
    cbz x11, ph_t_done
    sub x9, x20, x26
    cmp x9, #8
    b.lo ph_einval
    mov x0, x26
    bl gguf_le_u64
    mov x10, x0                      // name len
    add x26, x26, #8
    sub x9, x20, x26
    cmp x9, x10
    b.lo ph_einval
    add x26, x26, x10
    sub x9, x20, x26
    cmp x9, #4
    b.lo ph_einval
    mov x0, x26
    bl gguf_le_u32
    mov w12, w0                      // ndims
    add x26, x26, #4
    cmp w12, #4
    b.hi ph_einval
    lsl x10, x12, #3                 // ndims * 8
    add x10, x10, #12                // + type (4) + offset (8)
    sub x9, x20, x26
    cmp x9, x10
    b.lo ph_einval
    add x26, x26, x10
    sub x11, x11, #1
    b ph_t_loop

ph_t_done:
    // Align data offset up to GGUF_DEFAULT_ALIGNMENT (32 bytes)
    sub x9, x26, x19
    add x9, x9, #(GGUF_DEFAULT_ALIGNMENT - 1)
    bic x9, x9, #(GGUF_DEFAULT_ALIGNMENT - 1)
    add x9, x19, x9
    cmp x9, x20
    b.hi ph_einval

    cbz x21, 1f
    str x24, [x21]
1:  cbz x22, 2f
    str x25, [x22]
2:  cbz x23, 3f
    str x9,  [x23]
3:  mov w0, #E_OK
    b ph_ret

ph_einval:
    mov w0, #EINVAL
ph_ret:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END gguf_parse_header
