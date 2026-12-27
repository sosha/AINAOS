// gui/client/stoundi_client.S — Clean client API for Stoundi UI -> EL0 daemon.
// Communicates strictly through include/stoundi_abi.inc SHM mailbox layout.
// Zero direct kernel or HAL register access from gui/screens/stoundi.S.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/stoundi_abi.inc"

.section .bss
BSS_U64 g_stoundi_shm_va
BSS_U64 g_stoundi_ipc_notify_fn      // optional fn() -> w0 = E_OK / -errno

.section .text

// stoundi_client_init(x0 = shm_base_ptr, x1 = ipc_notify_fn_or_0)
FUNC_BEGIN stoundi_client_init
    ADR_ABS x9, g_stoundi_shm_va
    str x0, [x9]
    ADR_ABS x9, g_stoundi_ipc_notify_fn
    str x1, [x9]
    ret
FUNC_END stoundi_client_init

// stoundi_client_status() -> w0 = STOUNDI_STATUS_* or ENODEV (-19)
FUNC_BEGIN stoundi_client_status
    ADR_ABS x9, g_stoundi_shm_va
    ldr x10, [x9]
    cbz x10, 1f
    ldr w11, [x10, #ST_OFF_MAGIC_U32]
    LOAD32 w12, STOUNDI_MAGIC_VAL
    cmp w11, w12
    b.ne 1f
    ldr w0, [x10, #ST_OFF_STATUS_U32]
    ret
1:
    mov w0, #ENODEV
    ret
FUNC_END stoundi_client_status

// stoundi_client_submit(x0 = prompt_cstr) -> w0 = new req_seq (>=1) or -errno
FUNC_BEGIN stoundi_client_submit
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0

    ADR_ABS x9, g_stoundi_shm_va
    ldr x20, [x9]
    cbz x20, 3f

    // Copy prompt bounded to ST_PROMPT_CAP
    add x0, x20, #ST_OFF_PROMPT_BUF
    mov x1, x19
    mov x2, #ST_PROMPT_CAP
    bl lib_str_copy

    // Increment req_seq with release barrier so prompt is visible to daemon
    ldr w1, [x20, #ST_OFF_REQ_SEQ_U32]
    add w1, w1, #1
    add x9, x20, #ST_OFF_REQ_SEQ_U32
    stlr w1, [x9]
    mov w19, w1

    // Trigger optional IPC notify
    ADR_ABS x9, g_stoundi_ipc_notify_fn
    ldr x10, [x9]
    cbz x10, 1f
    blr x10
    cmp w0, #0
    b.lt 2f
1:
    mov w0, w19
2:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
3:
    mov w0, #ENODEV
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END stoundi_client_submit

// stoundi_client_poll(w0 = expected_seq, x1 = out_reply_buf, x2 = cap) -> w0 = 1 ready, 0 pending, -errno
FUNC_BEGIN stoundi_client_poll
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADR_ABS x9, g_stoundi_shm_va
    ldr x10, [x9]
    cbz x10, 3f
    add x9, x10, #ST_OFF_ACK_SEQ_U32
    ldar w11, [x9]
    cmp w11, w0
    b.lo 2f                          // still pending
    mov x0, x1
    add x1, x10, #ST_OFF_REPLY_BUF
    bl lib_str_copy
    mov w0, #1
    b 4f
2:
    mov w0, #0
    b 4f
3:
    mov w0, #ENODEV
4:
    ldp x29, x30, [sp], #16
    ret
FUNC_END stoundi_client_poll
