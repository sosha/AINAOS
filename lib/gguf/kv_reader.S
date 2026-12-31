// lib/gguf/kv_reader.S — Bounds-checked GGUF v3 metadata KV lookup.
// Lets Stoundi read architecture, block_count, embedding_length, head_count,
// head_count_kv, key_length, sliding_window, rms_epsilon, rope.freq_base,
// bos/eos token IDs, and tensor descriptors directly from ANY real GGUF file!

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/gguf_abi.inc"

.section .text

// internal: key_eq(x0 = gguf_key_ptr, x1 = gguf_key_len, x2 = target_cstr) -> w0 = 1/0
.type key_eq, @function
key_eq:
    mov x3, #0
1:
    cmp x3, x1
    b.hs 2f
    ldrb w4, [x2, x3]
    cbz w4, 3f                       // target shorter than gguf key
    ldrb w5, [x0, x3]
    cmp w4, w5
    b.ne 3f
    add x3, x3, #1
    b 1b
2:
    ldrb w4, [x2, x3]
    cmp w4, #0
    cset w0, eq
    ret
3:
    mov w0, #0
    ret

// gguf_find_kv(x0 = base, x1 = size, x2 = key_cstr,
//              x3 = out_vtype_u32, x4 = out_val_ptr_u64) -> w0 = E_OK / ENOENT / EINVAL
FUNC_BEGIN gguf_find_kv
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                      // base
    add x20, x0, x1                  // end
    mov x21, x2                      // target key_cstr
    mov x22, x3                      // out_vtype
    mov x23, x4                      // out_val_ptr

    cmp x1, #GGUF_HDR_SIZE
    b.lo fk_einval
    mov x0, x19
    bl gguf_le_u32
    mov w9, w0
    LOAD32 w10, GGUF_MAGIC
    cmp w9, w10
    b.ne fk_einval
    add x0, x19, #GGUF_HDR_VER_U32
    bl gguf_le_u32
    cmp w0, #GGUF_VERSION_3
    b.ne fk_einval
    add x0, x19, #GGUF_HDR_NKV_U64
    bl gguf_le_u64
    mov x24, x0
    add x25, x19, #GGUF_HDR_SIZE     // cur

fk_loop:
    cbz x24, fk_enoent
    sub x9, x20, x25
    cmp x9, #8
    b.lo fk_einval
    mov x0, x25
    bl gguf_le_u64
    mov x26, x0                      // key_len
    add x25, x25, #8
    sub x9, x20, x25
    cmp x9, x26
    b.lo fk_einval
    mov x0, x25                      // key_ptr
    add x25, x25, x26                // advance past key
    sub x9, x20, x25
    cmp x9, #4
    b.lo fk_einval
    str x0, [sp, #-16]!              // gguf_le_u32 clobbers x0; preserve key_ptr
    mov x0, x25
    bl gguf_le_u32
    mov w12, w0                      // vtype
    add x25, x25, #4
    ldr x0, [sp], #16                // restore key_ptr

    // Compare key name
    mov x1, x26
    mov x2, x21
    str w12, [sp, #-16]!
    bl key_eq
    ldr w12, [sp], #16
    cbnz w0, fk_found

    // Skip value
    mov x0, x25
    mov x1, x20
    mov w2, w12
    bl gguf_skip_value
    cbz x0, fk_einval
    mov x25, x0
    sub x24, x24, #1
    b fk_loop

fk_found:
    cbz x22, 1f
    str w12, [x22]
1:  cbz x23, 2f
    str x25, [x23]
2:  mov w0, #E_OK
    b fk_ret

fk_enoent:
    mov w0, #ENOENT
    b fk_ret
fk_einval:
    mov w0, #EINVAL
fk_ret:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END gguf_find_kv

// gguf_get_u32(x0 = base, x1 = size, x2 = key_cstr, x3 = out_u32) -> w0 = E_OK / -errno
FUNC_BEGIN gguf_get_u32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    sub sp, sp, #16                  // [sp]=vtype, [sp+8]=val_ptr
    mov x19, x3
    add x3, sp, #0
    add x4, sp, #8
    bl gguf_find_kv
    cbnz w0, 1f
    ldr w9, [sp, #0]
    cmp w9, #GGUF_TYPE_UINT32
    b.ne 2f
    ldr x0, [sp, #8]
    bl gguf_le_u32
    str w0, [x19]
    mov w0, #E_OK
    b 1f
2:  mov w0, #EINVAL
1:
    add sp, sp, #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END gguf_get_u32

// gguf_get_f32(x0 = base, x1 = size, x2 = key_cstr, x3 = out_f32) -> w0 = E_OK / -errno
FUNC_BEGIN gguf_get_f32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    sub sp, sp, #16
    mov x19, x3
    add x3, sp, #0
    add x4, sp, #8
    bl gguf_find_kv
    cbnz w0, 1f
    ldr w9, [sp, #0]
    cmp w9, #GGUF_TYPE_FLOAT32
    b.ne 2f
    ldr x0, [sp, #8]
    bl gguf_le_u32
    str w0, [x19]
    mov w0, #E_OK
    b 1f
2:  mov w0, #EINVAL
1:
    add sp, sp, #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END gguf_get_f32

// gguf_find_tensor(x0 = base, x1 = size, x2 = tensor_name_cstr,
//                  x3 = out_desc_64B) -> w0 = E_OK / ENOENT / EINVAL
// Fills include/gguf_abi.inc GGT_* descriptor with absolute data pointer!
FUNC_BEGIN gguf_find_tensor
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    sub sp, sp, #32                  // [sp]=nt, [sp+8]=nkv, [sp+16]=data_base

    mov x19, x0                      // base
    add x20, x0, x1                  // end
    mov x21, x2                      // target name
    mov x22, x3                      // out_desc

    // Validate header and get data_base
    add x2, sp, #0
    add x3, sp, #8
    add x4, sp, #16
    bl gguf_parse_header
    cbnz w0, ft_ret

    // Advance past KV table to start of tensor descriptors
    ldr x23, [sp, #0]                // n_tensors
    ldr x24, [sp, #8]                // n_kv
    add x25, x19, #GGUF_HDR_SIZE
ft_skip_kv:
    cbz x24, ft_scan
    mov x0, x25
    bl gguf_le_u64
    mov x10, x0
    add x25, x25, #8
    add x25, x25, x10
    mov x0, x25
    bl gguf_le_u32
    mov w2, w0
    add x25, x25, #4
    mov x0, x25
    mov x1, x20
    bl gguf_skip_value
    cbz x0, ft_einval
    mov x25, x0
    sub x24, x24, #1
    b ft_skip_kv

ft_scan:
    cbz x23, ft_enoent
    mov x0, x25
    bl gguf_le_u64
    mov x26, x0                      // name len
    add x25, x25, #8
    mov x0, x25                      // name ptr
    add x25, x25, x26                // advance past name
    mov x1, x26
    mov x2, x21
    str x0, [sp, #24]                // save name_ptr
    bl key_eq
    mov x26, x0                      // preserve result across byte-gather calls
    mov x0, x25
    bl gguf_le_u32
    mov w12, w0                      // ndims
    add x25, x25, #4
    mov x13, #1                      // ne0
    mov x14, #1                      // ne1
    mov x15, #0                      // dim idx
ft_dims:
    cmp x15, x12
    b.hs ft_dims_done
    mov x0, x25
    bl gguf_le_u64
    mov x16, x0
    add x25, x25, #8
    cmp x15, #0
    csel x13, x16, x13, eq
    cmp x15, #1
    csel x14, x16, x14, eq
    add x15, x15, #1
    b ft_dims
ft_dims_done:
    mov x0, x25
    bl gguf_le_u32
    mov w17, w0                      // ggml_type
    add x25, x25, #4
    mov x0, x25
    bl gguf_le_u64
    mov x16, x0                      // rel data_off
    add x25, x25, #8
    cbnz x26, ft_found
    sub x23, x23, #1
    b ft_scan

ft_found:
    cbz x22, ft_ok
    ldr x9, [sp, #24]
    str x9,  [x22, #GGT_OFF_NAME_PTR_U64]
    ldr x10, [sp, #16]               // data_base
    add x11, x10, x16
    str x11, [x22, #GGT_OFF_DATA_PTR_U64]
    str x16, [x22, #GGT_OFF_DATA_OFF_U64]
    str x13, [x22, #GGT_OFF_NE0_U64]
    str x14, [x22, #GGT_OFF_NE1_U64]
    str w17, [x22, #GGT_OFF_TYPE_U32]
    str w12, [x22, #GGT_OFF_NDIMS_U32]
    mul x1, x13, x14
    mov w0, w17
    bl gguf_tensor_byte_size
    str x0,  [x22, #GGT_OFF_BYTE_SIZE_U64]
    str xzr, [x22, #GGT_OFF_RESERVED_U64]
ft_ok:
    mov w0, #E_OK
    b ft_ret
ft_enoent:
    mov w0, #ENOENT
    b ft_ret
ft_einval:
    mov w0, #EINVAL
ft_ret:
    add sp, sp, #32
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END gguf_find_tensor
