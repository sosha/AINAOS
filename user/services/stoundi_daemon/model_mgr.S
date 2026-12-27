// user/services/stoundi_daemon/model_mgr.S — Pure EL0 model selector for Stoundi.
// Implements the dual-model strategy:
//   1. Prefer an external real GGUF Q4_K_M model (e.g. gemma-3-270m-it-Q4_K_M.gguf
//      from the cache/userdata partition) loaded into the 1 GiB model arena.
//   2. Fall back seamlessly to the tiny embedded GGUF model inside boot.img if no
//      external model is present or validation fails.
// Zero kernel .text mixed in! Pure library + SHM ABI.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/gguf_abi.inc"
.include "include/stoundi_abi.inc"

.section .rodata
.balign 4
emb_model_name:
    .asciz "embedded-tiny.gguf"

.section .text

// stoundi_select_model(x0 = shm_base,
//                      x1 = ext_reader_fn_or_0, x2 = ext_ctx, x3 = ext_bytes,
//                      x4 = emb_base, x5 = emb_bytes,
//                      x6 = arena_base, x7 = arena_size)
//   -> w0 = STOUNDI_MODEL_SRC_* (0=emb, 1=store) or negative errno on total failure.
// Writes active model source, byte size, and name into SHM header.
FUNC_BEGIN stoundi_select_model
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    sub sp, sp, #16                  // [sp]=out_ntensors, [sp+8]=out_data_base

    mov x19, x0                      // shm_base
    mov x20, x1                      // ext_reader_fn
    mov x21, x2                      // ext_ctx
    mov x22, x3                      // ext_bytes
    mov x23, x4                      // emb_base
    mov x24, x5                      // emb_bytes
    mov x25, x6                      // arena_base
    mov x26, x7                      // arena_size

    // 1. Try external storage GGUF first if reader and size are valid
    cbz x20, sm_try_emb
    cmp x22, #GGUF_HDR_SIZE
    b.lo sm_try_emb
    cmp x22, x26
    b.hi sm_try_emb

    mov x0, x20
    mov x1, x21
    mov x2, x22
    mov x3, x25
    mov x4, x26
    add x5, sp, #0
    add x6, sp, #8
    bl gguf_load_into_arena
    cbnz w0, sm_try_emb

    mov w0, #STOUNDI_MODEL_SRC_STORE
    str w0, [x19, #ST_OFF_MODEL_SRC_U32]
    str x22, [x19, #ST_OFF_MODEL_BYTES_U64]
    str wzr, [x19, #ST_OFF_ERR_CODE_I32]
    b sm_done

sm_try_emb:
    // 2. Fallback to embedded tiny GGUF inside boot image
    ADR_ABS x0, gguf_mem_read_at
    mov x1, x23
    mov x2, x24
    mov x3, x25
    mov x4, x26
    add x5, sp, #0
    add x6, sp, #8
    bl gguf_load_into_arena
    cbnz w0, sm_err

    mov w0, #STOUNDI_MODEL_SRC_EMB
    str w0, [x19, #ST_OFF_MODEL_SRC_U32]
    str x24, [x19, #ST_OFF_MODEL_BYTES_U64]
    str wzr, [x19, #ST_OFF_ERR_CODE_I32]
    add x0, x19, #ST_OFF_MODEL_NAME_BUF
    ADR_ABS x1, emb_model_name
    mov x2, #ST_MODEL_NAME_CAP
    bl lib_str_copy
    mov w0, #STOUNDI_MODEL_SRC_EMB
    b sm_done

sm_err:
    str w0, [x19, #ST_OFF_ERR_CODE_I32]
    mov w1, #STOUNDI_STATUS_ERROR
    str w1, [x19, #ST_OFF_STATUS_U32]
sm_done:
    add sp, sp, #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END stoundi_select_model
