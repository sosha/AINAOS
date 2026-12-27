// lib/gguf/loader.S — Pluggable GGUF model loader (embedded memory OR eMMC/storage).
// Consumes any reader callback: read_at(x0=ctx, x1=offset, x2=dst, x3=len) -> x0=bytes / -errno.
//
// Lets Stoundi use ONE loader path for both:
//   - tiny embedded GGUF fallback inside boot.img (gguf_mem_read_at)
//   - real multi-hundred-MB GGUF models streamed from eMMC into the 1 GiB model arena

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/gguf_abi.inc"

.section .text

// gguf_mem_read_at(x0 = base_ptr, x1 = offset, x2 = dst, x3 = len) -> x0 = len
// Simple memory-backed reader callback for embedded GGUF models.
FUNC_BEGIN gguf_mem_read_at
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x3
    add x1, x0, x1                   // src = base + offset
    mov x0, x2                       // dst
    mov x2, x3                       // len
    bl lib_mem_copy
    mov x0, x19
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END gguf_mem_read_at

// gguf_load_into_arena(x0 = reader_fn, x1 = reader_ctx, x2 = total_bytes,
//                      x3 = arena_base, x4 = arena_size,
//                      x5 = out_ntensors, x6 = out_data_base) -> w0 = E_OK / -errno
// Streams the model in 64 KiB chunks into the DRAM arena, bounds-checks capacity,
// and validates the GGUF v3 header + tensor table immediately after loading.
FUNC_BEGIN gguf_load_into_arena
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                      // reader_fn
    mov x20, x1                      // reader_ctx
    mov x21, x2                      // total_bytes
    mov x22, x3                      // arena_base
    mov x23, x5                      // out_ntensors
    mov x24, x6                      // out_data_base

    cmp x21, #GGUF_HDR_SIZE
    b.lo gl_einval
    cmp x21, x4
    b.hi gl_enomem                   // model exceeds arena capacity

    mov x25, #0                      // offset = 0
    mov x26, #0x10000                // 64 KiB chunk size
gl_chunk:
    cmp x25, x21
    b.hs gl_validate
    sub x3, x21, x25
    cmp x3, x26
    csel x3, x26, x3, hi             // len = min(remaining, 64 KiB)
    mov x0, x20                      // ctx
    mov x1, x25                      // off
    add x2, x22, x25                 // dst
    str x3, [sp, #-16]!
    blr x19
    ldr x3, [sp], #16
    cmp x0, #0
    b.lt gl_ret                      // propagate reader -errno
    cmp x0, x3
    b.ne gl_eio                      // short read
    add x25, x25, x3
    b gl_chunk

gl_validate:
    mov x0, x22                      // base
    mov x1, x21                      // total_bytes
    mov x2, x23                      // out_ntensors
    mov x3, #0                       // out_nkv
    mov x4, x24                      // out_data_base
    bl gguf_parse_header
    b gl_ret

gl_einval:
    mov w0, #EINVAL
    b gl_ret
gl_enomem:
    mov w0, #ENOMEM
    b gl_ret
gl_eio:
    mov w0, #EIO
gl_ret:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END gguf_load_into_arena
