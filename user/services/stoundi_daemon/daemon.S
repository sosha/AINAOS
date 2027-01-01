// user/services/stoundi_daemon/daemon.S — Pure request-serving handler for Stoundi EL0 daemon.
// Zero kernel .text mixed in! Communicates strictly through include/stoundi_abi.inc.
// Takes a pluggable inference callback:
//   infer_fn(x0 = prompt_cstr, x1 = reply_dst, x2 = reply_cap) -> w0 = E_OK / -errno
// so the exact same daemon loop runs with:
//   - embedded tiny GGUF model (boot.img fallback)
//   - real GGUF Q4_K_M models (gemma-3-270m, qwen2.5-0.5b, tinyllama-1.1b)
//   - deterministic test fakes in QEMU CI harnesses.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/stoundi_abi.inc"

.section .text

// stoundi_daemon_init_shm(x0 = shm_base) -> w0 = E_OK / EINVAL
FUNC_BEGIN stoundi_daemon_init_shm
    cbz x0, 1f
    str wzr, [x0, #ST_OFF_REQ_SEQ_U32]
    str wzr, [x0, #ST_OFF_ACK_SEQ_U32]
    str wzr, [x0, #ST_OFF_REQ_CNT_U32]
    str wzr, [x0, #ST_OFF_ERR_CODE_I32]
    mov w1, #STOUNDI_ABI_VERSION
    str w1,  [x0, #ST_OFF_ABI_VER_U32]
    mov w1, #STOUNDI_STATUS_READY
    str w1,  [x0, #ST_OFF_STATUS_U32]
    LOAD32 w1, STOUNDI_MAGIC_VAL
    add x9, x0, #ST_OFF_MAGIC_U32
    stlr w1, [x9]                    // publish magic last with release semantics
    mov w0, #E_OK
    ret
1:
    mov w0, #EINVAL
    ret
FUNC_END stoundi_daemon_init_shm

// stoundi_daemon_step(x0 = shm_base, x1 = infer_fn) -> w0 = 1 served, 0 idle, -errno error
// Checks ST_OFF_REQ_SEQ_U32 > ST_OFF_ACK_SEQ_U32; if pending, marks BUSY, runs
// infer_fn, increments req_cnt, publishes ack_seq with release barrier, and marks READY.
FUNC_BEGIN stoundi_daemon_step
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0                      // shm_base
    mov x20, x1                      // infer_fn
    cbz x19, ds_einval
    cbz x20, ds_einval

    add x9, x19, #ST_OFF_REQ_SEQ_U32
    ldar w21, [x9]                   // req_seq
    ldr w22, [x19, #ST_OFF_ACK_SEQ_U32]
    cmp w21, w22
    b.ls ds_idle

    // Mark BUSY
    mov w9, #STOUNDI_STATUS_BUSY
    str w9, [x19, #ST_OFF_STATUS_U32]

    // Call pluggable inference callback (prompt in SHM, reply dst in SHM)
    add x0, x19, #ST_OFF_PROMPT_BUF
    add x1, x19, #ST_OFF_REPLY_BUF
    mov x2, #ST_REPLY_CAP
    blr x20
    str w0, [x19, #ST_OFF_ERR_CODE_I32]

    // Update request counter & status
    ldr w9, [x19, #ST_OFF_REQ_CNT_U32]
    add w9, w9, #1
    str w9, [x19, #ST_OFF_REQ_CNT_U32]
    cmp w0, #0
    mov w9, #STOUNDI_STATUS_READY
    mov w10, #STOUNDI_STATUS_ERROR
    csel w9, w9, w10, ge
    str w9, [x19, #ST_OFF_STATUS_U32]

    // Publish ack_seq LAST with release barrier so reply is fully visible
    add x9, x19, #ST_OFF_ACK_SEQ_U32
    stlr w21, [x9]
    mov w0, #1
    b ds_ret

ds_idle:
    mov w0, #0
    b ds_ret
ds_einval:
    mov w0, #EINVAL
ds_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END stoundi_daemon_step
