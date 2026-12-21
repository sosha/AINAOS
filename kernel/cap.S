// kernel/cap.S — Uniform Device & OS Capability Registry (#56, #117, #69).
//
// Provides a single table-driven capability descriptor registry shared by the
// background LLM action harness and the interactive Slab-Metro GUI.

.equ CAP_ID_OFF,      0
.equ CAP_NAME_OFF,    8
.equ CAP_STATE_OFF,   16
.equ CAP_PROMPT_OFF,  24
.equ CAP_HANDLER_OFF, 32
.equ CAP_CALLS_OFF,   40
.equ CAP_SIZE,        48
.equ CAP_COUNT,       7

.section .data
.balign 8
.global g_cap_table
g_cap_table:
    // Entry 0: SYS.INFO
    .quad cap_id_sys,   cap_nm_sys,   cap_st_live, cap_pr_sys,   cap_fn_sys,   0
    // Entry 1: CAM.OPEN
    .quad cap_id_cam,   cap_nm_cam,   cap_st_stub, cap_pr_cam,   cap_fn_stub,  0
    // Entry 2: NET.STAT
    .quad cap_id_net,   cap_nm_net,   cap_st_stub, cap_pr_net,   cap_fn_stub,  0
    // Entry 3: TEL.IDLE
    .quad cap_id_tel,   cap_nm_tel,   cap_st_stub, cap_pr_tel,   cap_fn_stub,  0
    // Entry 4: SEC.SCAN
    .quad cap_id_sec,   cap_nm_sec,   cap_st_stub, cap_pr_sec,   cap_fn_stub,  0
    // Entry 5: AUDIO.BEEP
    .quad cap_id_aud,   cap_nm_aud,   cap_st_stub, cap_pr_aud,   cap_fn_stub,  0
    // Entry 6: APP.DEMO (#56 windowed EL0 demo app, kernel/win.S)
    .quad cap_id_app,   cap_nm_app,   cap_st_live, cap_pr_app,   cap_fn_app,   0

.section .bss
.balign 8
.global g_cap_last_msg
g_cap_last_msg:
    .zero 96

.global g_cap_denied
g_cap_denied:
    .quad 0

.section .text
.align 4

cap_streq:
1:
    ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov w0, #1
    ret
2:
    mov w0, #0
    ret

// Copy NUL-terminated src (x1) to dst (x0), advancing x0 to trailing NUL.
cap_append:
1:
    ldrb w2, [x1], #1
    cbz w2, 2f
    strb w2, [x0], #1
    b 1b
2:
    strb wzr, [x0]
    ret

// Append decimal u64 (x1) to dst (x0), advancing x0.
cap_append_dec:
    sub sp, sp, #32
    mov x6, sp
    mov x2, x6
    mov x3, #10
    cbnz x1, 1f
    mov w4, #'0'
    strb w4, [x0], #1
    strb wzr, [x0]
    add sp, sp, #32
    ret
1:
    cbz x1, 2f
    udiv x4, x1, x3
    msub x5, x4, x3, x1
    add w5, w5, #'0'
    strb w5, [x2], #1
    mov x1, x4
    b 1b
2:
    cmp x2, x6
    b.ls 3f
    ldrb w4, [x2, #-1]!
    strb w4, [x0], #1
    b 2b
3:
    strb wzr, [x0]
    add sp, sp, #32
    ret

// cap_fn_sys(x0 = cap_entry_ptr) -> live telemetry string in g_cap_last_msg
cap_fn_sys:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov x19, x0

    adrp x20, g_cap_last_msg
    add x20, x20, :lo12:g_cap_last_msg
    mov x0, x20
    adr x1, msg_cap_sys_pre
    bl cap_append
    mov x21, x0

    bl timer_uptime_ms
    mov x1, x0
    mov x0, x21
    bl cap_append_dec
    mov x21, x0

    adr x1, msg_cap_ms_irqs
    bl cap_append
    adrp x9, g_irq_counter
    add x9, x9, :lo12:g_irq_counter
    ldr x1, [x9]
    bl cap_append_dec

    adr x1, msg_cap_sys_calls
    bl cap_append
    ldr x1, [x19, #CAP_CALLS_OFF]
    bl cap_append_dec

    mov x0, #0
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// cap_fn_app(x0 = cap_entry_ptr) -> launch the windowed EL0 demo app
// (kernel/win.S); result string in g_cap_last_msg.
cap_fn_app:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    bl win_launch
    mov x20, x0                      // pid (>0) or -errno
    adrp x21, g_cap_last_msg
    add x21, x21, :lo12:g_cap_last_msg
    mov x0, x21
    cmp x20, #0
    b.gt 1f
    adr x1, msg_cap_app_err
    bl cap_append
    mov x21, x0
    neg x1, x20
    mov x0, x21
    bl cap_append_dec
    b 2f
1:
    adr x1, msg_cap_app_ok
    bl cap_append
    mov x21, x0
    mov x1, x20
    mov x0, x21
    bl cap_append_dec
2:
    mov x0, x20                      // propagate win_launch result (pid / -errno)
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// cap_fn_app(x0 = cap_entry_ptr) -> launch the windowed EL0 demo app
// (kernel/win.S); result string in g_cap_last_msg.
cap_fn_app:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    bl win_launch
    mov x20, x0                      // pid (>0) or -errno
    adrp x21, g_cap_last_msg
    add x21, x21, :lo12:g_cap_last_msg
    mov x0, x21
    cmp x20, #0
    b.gt 1f
    adr x1, msg_cap_app_err
    bl cap_append
    mov x21, x0
    neg x1, x20
    mov x0, x21
    bl cap_append_dec
    b 2f
1:
    adr x1, msg_cap_app_ok
    bl cap_append
    mov x21, x0
    mov x1, x20
    mov x0, x21
    bl cap_append_dec
2:
    mov x0, x20                      // propagate win_launch result (pid / -errno)
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// cap_fn_app(x0 = cap_entry_ptr) -> launch the windowed EL0 demo app
// (kernel/win.S); result string in g_cap_last_msg.
cap_fn_app:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    bl win_launch
    mov x20, x0                      // pid (>0) or -errno
    adrp x21, g_cap_last_msg
    add x21, x21, :lo12:g_cap_last_msg
    mov x0, x21
    cmp x20, #0
    b.gt 1f
    adr x1, msg_cap_app_err
    bl cap_append
    mov x21, x0
    neg x1, x20
    mov x0, x21
    bl cap_append_dec
    b 2f
1:
    adr x1, msg_cap_app_ok
    bl cap_append
    mov x21, x0
    mov x1, x20
    mov x0, x21
    bl cap_append_dec
2:
    mov x0, x20                      // propagate win_launch result (pid / -errno)
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// cap_invoke(x0 = action_id_cstr) -> x0 = 0 on match, -1 if unknown
.global cap_invoke
.type cap_invoke, @function
cap_invoke:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0                      // action id string
    mov x22, x1                      // caller class
    adrp x20, g_cap_table
    add x20, x20, :lo12:g_cap_table
    mov x21, #0
1:
    cmp x21, #CAP_COUNT
    b.hs 9f
    mov x9, #CAP_SIZE
    mul x9, x21, x9
    add x9, x20, x9
    ldr x0, [x9, #CAP_ID_OFF]
    mov x1, x19
    stp x9, xzr, [sp, #-16]!
    bl cap_streq
    ldp x9, xzr, [sp], #16
    cbnz w0, 2f
    add x21, x21, #1
    b 1b
2:
    // State gate (#142): only LIVE entries execute.
    ldr x10, [x9, #CAP_STATE_OFF]
    adrp x11, cap_st_live
    add x11, x11, :lo12:cap_st_live
    cmp x10, x11
    b.ne cap_deny_stub
    // Caller-class policy gate (#142): per-entry policy vs x22 class.
    ldr x10, [x9, #CAP_POLICY_OFF]
    cbz x10, cap_run               // ALLOW_ALL
    cmp x10, #CAP_POLICY_NO_DAEMON
    b.ne cap_policy_shell_only
    cmp x22, #1                    // daemon action path?
    b.eq cap_deny_policy
    b cap_run
cap_policy_shell_only:
    cmp x22, #0                    // shell class only
    b.ne cap_deny_policy
cap_run:
    ldr x10, [x9, #CAP_CALLS_OFF]
    add x10, x10, #1
    str x10, [x9, #CAP_CALLS_OFF]
    ldr x11, [x9, #CAP_HANDLER_OFF]
    mov x0, x9
    blr x11
    b 8f
cap_deny_stub:
    adr x11, str_cap_deny_pre      // expdb prefix "cap-deny "
    adr x12, str_cap_denied_msg    // "denied (stub capability)"
    b cap_denied
cap_deny_policy:
    adr x11, str_cap_deny_pol_pre  // expdb prefix "cap-deny-policy "
    adr x12, str_cap_denied_pol_msg // "denied (caller policy)"
    // fall through
cap_denied:
    // Common denial tail: count, expdb-log (prefix+id), set last_msg.
    // x11 = expdb prefix, x12 = deny message (moved to callee-saved x21).
    mov x21, x12
    adrp x10, g_cap_denied
    add x10, x10, :lo12:g_cap_denied
    ldr x13, [x10]
    add x13, x13, #1
    str x13, [x10]
    sub sp, sp, #48
    mov x10, sp
cap_deny_copy:
    ldrb w12, [x11], #1
    strb w12, [x10], #1
    cbnz w12, cap_deny_copy
    sub x10, x10, #1                 // overwrite trailing NUL with the id
    mov x12, x19
cap_deny_id:
    ldrb w13, [x12], #1
    strb w13, [x10], #1
    cbnz w13, cap_deny_id
    mov x0, #3
    adr x1, str_cap_comp
    mov x2, sp
    bl expdb_log_str
    add sp, sp, #48
    adrp x0, g_cap_last_msg
    add x0, x0, :lo12:g_cap_last_msg
    mov x1, x21
    bl cap_append
    mov x0, #-13                     // -EPERM
    b 8f
9:
    mov x0, #-1
8:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// cap_get(x0 = index) -> x0 = cap_entry_ptr or 0
.global cap_get
.type cap_get, @function
cap_get:
    cmp x0, #CAP_COUNT
    b.hs 1f
    adrp x9, g_cap_table
    add x9, x9, :lo12:g_cap_table
    mov x10, #CAP_SIZE
    mul x10, x0, x10
    add x0, x9, x10
    ret
1:
    mov x0, #0
    ret

// cap_get_last() -> x0 = g_cap_last_msg pointer
.global cap_get_last
.type cap_get_last, @function
cap_get_last:
    adrp x0, g_cap_last_msg
    add x0, x0, :lo12:g_cap_last_msg
    ret

// cap_dump() — prints all registered capabilities to UART
.global cap_dump
.type cap_dump, @function
cap_dump:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adr x0, msg_cap_hdr
    bl uart_puts

    adrp x19, g_cap_table
    add x19, x19, :lo12:g_cap_table
    mov x20, #0
1:
    cmp x20, #CAP_COUNT
    b.hs 2f
    mov x9, #CAP_SIZE
    mul x9, x20, x9
    add x9, x19, x9

    stp x9, xzr, [sp, #-16]!
    adr x0, msg_cap_ind
    bl uart_puts
    ldr x9, [sp]
    ldr x0, [x9, #CAP_ID_OFF]
    bl uart_puts
    adr x0, msg_cap_sp
    bl uart_puts
    ldr x9, [sp]
    ldr x0, [x9, #CAP_STATE_OFF]
    bl uart_puts
    adr x0, msg_cap_calls
    bl uart_puts
    ldr x9, [sp]
    ldr x0, [x9, #CAP_CALLS_OFF]
    bl uart_putdec
    adr x0, msg_cap_sep
    bl uart_puts
    ldp x9, xzr, [sp], #16
    ldr x0, [x9, #CAP_NAME_OFF]
    bl uart_puts
    adr x0, msg_cap_crlf
    bl uart_puts

    add x20, x20, #1
    b 1b
2:
    adr x0, msg_cap_last
    bl uart_puts
    adrp x0, g_cap_last_msg
    add x0, x0, :lo12:g_cap_last_msg
    bl uart_puts
    adr x0, msg_cap_crlf
    bl uart_puts

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
cap_id_sys:  .asciz "SYS.INFO"
cap_nm_sys:  .asciz "System Telemetry"
cap_pr_sys:  .asciz "status"

cap_id_app:  .asciz "APP.DEMO"
cap_nm_app:  .asciz "Windowed Demo App"
cap_pr_app:  .asciz "appdemo"

cap_id_app:  .asciz "APP.DEMO"
cap_nm_app:  .asciz "Windowed Demo App"
cap_pr_app:  .asciz "appdemo"

cap_id_app:  .asciz "APP.DEMO"
cap_nm_app:  .asciz "Windowed Demo App"
cap_pr_app:  .asciz "appdemo"

cap_st_live: .asciz "LIVE"

msg_cap_hdr:     .asciz "capabilities:\r\n"
msg_cap_ind:     .asciz "  "
msg_cap_sp:      .asciz "  ["
msg_cap_calls:   .asciz "] calls="
msg_cap_sep:     .asciz "  "
msg_cap_par:     .asciz " ("
msg_cap_rpar:    .asciz ")"
msg_cap_sys_pre:   .asciz "SYS.INFO [LIVE] up="
str_cap_deny_pre:  .asciz "cap-deny "
str_cap_deny_pol_pre: .asciz "cap-deny-policy "
str_cap_comp:      .asciz "cap"
str_cap_denied_msg: .asciz "denied (stub capability)"
str_cap_denied_pol_msg: .asciz "denied (caller policy)"
msg_cap_ms_irqs:   .asciz "ms irqs="
msg_cap_sys_calls: .asciz " calls="
msg_cap_app_ok:    .asciz "APP.DEMO launched pid="
msg_cap_app_err:   .asciz "APP.DEMO launch err=-"
msg_cap_last:    .asciz "last: "
msg_cap_crlf:    .asciz "\r\n"
