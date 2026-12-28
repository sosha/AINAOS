// kernel/shell_debug/cli.S — Optional diag-gated debug CLI dispatcher (#354).
//
// Decouples debug command execution from the portable kernel runtime loop
// (kernel/runtime.S). When runtime g_diag_mode == 0 (normal demo boot),
// debug_cli_exec() refuses every command with EPERM (-1).

.include "include/asm_macros.inc"
.include "include/errno.inc"

.section .bss
BSS_U64 g_dbg_cli_handler
BSS_U32 g_dbg_cli_exec_count
BSS_U32 g_dbg_cli_denied_count

.section .text

// debug_cli_init(x0 = handler_fn(x0 = cmd_cstr) -> w0)
FUNC_BEGIN debug_cli_init
    ADR_ABS x9, g_dbg_cli_handler
    str x0, [x9]
    ADR_ABS x9, g_dbg_cli_exec_count
    str wzr, [x9]
    ADR_ABS x9, g_dbg_cli_denied_count
    str wzr, [x9]
    ret
FUNC_END debug_cli_init

// debug_cli_exec(x0 = cmd_cstr) -> w0 = handler result, EPERM (diag=0), or ENODEV
FUNC_BEGIN debug_cli_exec
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0

    bl diag_is_enabled
    cbz w0, 1f                       // demo mode => strictly denied

    cbz x19, 2f
    ADR_ABS x9, g_dbg_cli_handler
    ldr x20, [x9]
    cbz x20, 3f

    ADR_ABS x9, g_dbg_cli_exec_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]

    mov x0, x19
    blr x20
    b 9f

1:
    ADR_ABS x9, g_dbg_cli_denied_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    mov w0, #EPERM
    b 9f
2:
    mov w0, #EINVAL
    b 9f
3:
    mov w0, #ENODEV
9:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END debug_cli_exec

FUNC_BEGIN debug_cli_exec_count
    ADR_ABS x9, g_dbg_cli_exec_count
    ldr w0, [x9]
    ret
FUNC_END debug_cli_exec_count

FUNC_BEGIN debug_cli_denied_count
    ADR_ABS x9, g_dbg_cli_denied_count
    ldr w0, [x9]
    ret
FUNC_END debug_cli_denied_count
