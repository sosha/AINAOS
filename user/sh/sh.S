// user/sh/sh.S — minimal EL0 shell, supervised by init as PID 1 (#53).
//
// Runs entirely on EL0 syscalls (no kernel memory access): blocking
// byte-at-a-time SYS_READ (5) for input, SYS_WRITE (1) for output,
// SYS_TIME (8) for uptime, SYS_GETPID (7) and SYS_EXIT (0) for `exit`.
// `reboot`/`poweroff` send an IPC request to PID 1 (SYS_IPC_SEND 12) and
// then exit so init can act on it from its supervision loop — the shell
// has no direct PSCI access at EL0.
// init execs this image when a service-table entry is named "sh"
// (see user/init/sh_blob.S and init_spawn_svc in user/init/init.S);
// the shell loops until `exit`, then init reaps it and advances to the
// next table entry — exactly like any other supervised service.
//
// Commands: help, echo <text>, uptime, pid, exit, reboot, poweroff.
// Unknown commands are rejected by name. Line editing: CR/LF ends the line, backspace/DEL
// erase, printable ASCII is echoed, lines cap at 127 chars, and ESC
// sequences (arrow keys etc.) are swallowed — history recall is not
// implemented in this EL0 shell yet (the EL1 kernel shell has it).
//
// Register discipline (same pattern as user/init/svc.S): helpers
// (u_print/u_putdec/u_putc) use only x19/x20 + caller-saved temps and
// preserve x21-x28; the kernel preserves x19-x28 across syscalls.
//   x24 = linebuf pointer (set once at _start), x21-x23 = dispatch state.

#ifdef SH_USER_BUILD

.section .text
.align 4
.global _start
_start:
    sub sp, sp, #16              // read byte scratch at [sp]
    adr x24, linebuf
    adr x0, msg_banner
    bl u_print
    b sh_prompt

sh_prompt:
    adr x0, msg_prompt
    bl u_print
    adr x11, sh_len
    str xzr, [x11]
    adr x11, sh_esc
    str wzr, [x11]

sh_readloop:
    mov x0, #0                   // fd 0 (stdin)
    mov x1, sp
    mov x2, #1                   // one byte
    mov x8, #5                   // SYS_READ (blocking, yields in kernel)
    svc #0
    cmp x0, #1
    b.eq sh_got_byte
    mov x8, #2                   // SYS_YIELD: never spin hot on error
    svc #0
    b sh_readloop
sh_got_byte:
    ldrb w9, [sp]
    adr x11, sh_esc              // swallow ESC sequence bytes
    ldr w10, [x11]
    cbz w10, sh_not_escape
    sub w10, w10, #1
    str w10, [x11]
    b sh_readloop
sh_not_escape:
    cmp w9, #0x1B
    b.ne sh_check_eol
    mov w10, #2
    str w10, [x11]
    b sh_readloop
sh_check_eol:
    cmp w9, #0x0D
    b.eq sh_line_done
    cmp w9, #0x0A
    b.eq sh_line_done
    cmp w9, #0x7F
    b.eq sh_backspace
    cmp w9, #0x08
    b.eq sh_backspace
    cmp w9, #0x20
    b.lo sh_readloop             // other controls (incl. tab): ignore
    adr x11, sh_len
    ldr x10, [x11]
    cmp x10, #127
    b.hs sh_readloop             // line full: ignore extra bytes
    strb w9, [x24, x10]
    add x10, x10, #1
    str x10, [x11]
    mov x0, x9                   // echo the byte
    bl u_putc
    b sh_readloop
sh_backspace:
    adr x11, sh_len
    ldr x10, [x11]
    cbz x10, sh_readloop
    sub x10, x10, #1
    str x10, [x11]
    adr x0, msg_backspace
    bl u_print
    b sh_readloop
sh_line_done:
    adr x0, msg_crlf
    bl u_print
    b sh_dispatch

// sh_dispatch — tokenise linebuf (x24, length in sh_len) and run a command.
// x21 = line length, x22 = token1 length, x23 = arg offset.
sh_dispatch:
    adr x11, sh_len
    ldr x21, [x11]
    cbz x21, sh_prompt           // empty line: reprompt
    strb wzr, [x24, x21]         // NUL-terminate the line
    mov x22, #0
sh_tok_scan:
    cmp x22, x21
    b.hs sh_tok_done
    ldrb w9, [x24, x22]
    cmp w9, #0x20
    b.eq sh_tok_done
    cmp w9, #0x09
    b.eq sh_tok_done
    add x22, x22, #1
    b sh_tok_scan
sh_tok_done:
    mov x23, x22                 // arg = skip spaces/tabs after token1
sh_arg_skip:
    cmp x23, x21
    b.hs sh_arg_done
    ldrb w9, [x24, x23]
    cmp w9, #0x20
    b.eq sh_arg_adv
    cmp w9, #0x09
    b.ne sh_arg_done
sh_arg_adv:
    add x23, x23, #1
    b sh_arg_skip
sh_arg_done:
    adr x0, cmd_help
    mov x1, #4
    bl tok_eq
    cbnz x0, sh_do_help
    adr x0, cmd_echo
    mov x1, #4
    bl tok_eq
    cbnz x0, sh_do_echo
    adr x0, cmd_uptime
    mov x1, #6
    bl tok_eq
    cbnz x0, sh_do_uptime
    adr x0, cmd_pid
    mov x1, #3
    bl tok_eq
    cbnz x0, sh_do_pid
    adr x0, cmd_exit
    mov x1, #4
    bl tok_eq
    cbnz x0, sh_do_exit
    adr x0, cmd_reboot
    mov x1, #6
    bl tok_eq
    cbnz x0, sh_do_reboot
    adr x0, cmd_poweroff
    mov x1, #8
    bl tok_eq
    cbnz x0, sh_do_poweroff
    b sh_do_unknown

// tok_eq(x0 = cmd string, x1 = cmd length) -> x0 = 1 if token1 matches.
// Token1 is linebuf[0..x22). Clobbers x9-x11, x0, x1 only.
tok_eq:
    cmp x1, x22
    b.ne tok_eq_ne
    mov x9, #0
tok_eq_loop:
    cmp x9, x22
    b.hs tok_eq_yes
    ldrb w10, [x24, x9]
    ldrb w11, [x0, x9]
    cmp w10, w11
    b.ne tok_eq_ne
    add x9, x9, #1
    b tok_eq_loop
tok_eq_yes:
    mov x0, #1
    ret
tok_eq_ne:
    mov x0, #0
    ret

sh_do_help:
    adr x0, msg_help
    bl u_print
    b sh_prompt
sh_do_echo:
    add x0, x24, x23             // arg (NUL-terminated at line end)
    bl u_print
    adr x0, msg_crlf
    bl u_print
    b sh_prompt
sh_do_uptime:
    mov x8, #8                   // SYS_TIME: monotonic ns
    svc #0
    mov x9, #1000
    udiv x21, x0, x9             // ns -> us
    udiv x21, x21, x9            // us -> ms since boot
    adr x0, msg_uptime1
    bl u_print
    mov x0, x21
    bl u_putdec
    adr x0, msg_uptime2
    bl u_print
    b sh_prompt
sh_do_pid:
    mov x8, #7                   // SYS_GETPID
    svc #0
    mov x21, x0
    adr x0, msg_pid1
    bl u_print
    mov x0, x21
    bl u_putdec
    adr x0, msg_crlf
    bl u_print
    b sh_prompt
sh_do_exit:
    mov x0, #0
    mov x8, #0                   // SYS_EXIT: init reaps + advances
    svc #0
    b .
sh_do_reboot:
    adr x0, msg_reboot_req
    bl u_print
    adr x1, msg_ipc_reboot
    mov x2, #11                  // strlen("AINA_REBOOT")
    bl sh_ipc_send_req
    cmp x0, #0
    b.lt sh_reboot_ipc_fail
    // Sent: exit so init (blocked in SYS_WAIT) reaps us and polls its
    // mailbox before respawning anything. See init_poll_ipc in init.S.
    mov x0, #0
    mov x8, #0                   // SYS_EXIT
    svc #0
    b .
sh_reboot_ipc_fail:
    adr x0, msg_ipc_fail
    bl u_print
    b sh_prompt
sh_do_poweroff:
    adr x0, msg_poweroff_req
    bl u_print
    adr x1, msg_ipc_poweroff
    mov x2, #13                  // strlen("AINA_POWEROFF")
    bl sh_ipc_send_req
    cmp x0, #0
    b.lt sh_poweroff_ipc_fail
    mov x0, #0
    mov x8, #0                   // SYS_EXIT: init polls mailbox, then acts
    svc #0
    b .
sh_poweroff_ipc_fail:
    adr x0, msg_ipc_fail
    bl u_print
    b sh_prompt

// sh_ipc_send_req(x1 = magic, x2 = len) -> x0 = SYS_IPC_SEND result.
// Sends to PID 1 (init). Preserves x21-x28 (x19/x20 locals only).
sh_ipc_send_req:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x1
    mov x20, x2
    mov x0, #1                   // dst pid 1 (init)
    mov x1, x19
    mov x2, x20
    mov x8, #12                  // SYS_IPC_SEND
    svc #0
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
sh_do_unknown:
    adr x0, msg_unknown1
    bl u_print
    mov x25, #0                  // index in callee-saved regs: helpers and
sh_unk_loop:                     // the syscall path must not disturb them
    cmp x25, x22
    b.hs sh_unk_done
    ldrb w26, [x24, x25]
    mov x0, x26
    bl u_putc
    add x25, x25, #1
    b sh_unk_loop
sh_unk_done:
    adr x0, msg_crlf
    bl u_print
    b sh_prompt

// u_putc(x0 = byte) — write(1, &byte, 1). Preserves x21-x28 and x9-x18.
u_putc:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    sub sp, sp, #16
    strb w19, [sp]
    mov x0, #1
    mov x1, sp
    mov x2, #1
    mov x8, #1                   // SYS_WRITE
    svc #0
    add sp, sp, #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// u_print(x0 = NUL-terminated string) — write(1, s, strlen(s))
u_print:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, #0
1:
    ldrb w9, [x19, x20]
    cbz w9, 2f
    add x20, x20, #1
    b 1b
2:
    mov x0, #1
    mov x1, x19
    mov x2, x20
    mov x8, #1                   // SYS_WRITE
    svc #0
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// u_putdec(x0 = unsigned value) — print decimal via write(1, ...)
u_putdec:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    sub sp, sp, #48
    mov x20, sp
    add x20, x20, #40
    strb wzr, [x20]             // NUL terminator at scratch end
    cmp x19, #0
    b.ne 1f
    sub x20, x20, #1
    mov w9, #'0'
    strb w9, [x20]
    b 2f
1:
    cbz x19, 2f
    mov x10, #10
    udiv x11, x19, x10
    msub x12, x11, x10, x19    // remainder
    sub x20, x20, #1
    add w12, w12, #'0'
    strb w12, [x20]
    mov x19, x11
    b 1b
2:
    mov x0, #1
    mov x1, x20
    mov x2, sp
    add x2, x2, #40
    sub x2, x2, x20            // len = scratch_end - cursor
    mov x8, #1
    svc #0
    add sp, sp, #48
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_banner:
    .asciz "sh: EL0 shell ready (type 'help')\r\n"
msg_prompt:
    .asciz "sh> "
msg_crlf:
    .asciz "\r\n"
msg_backspace:
    .asciz "\010 \010"
msg_help:
    .asciz "commands: help echo uptime pid exit reboot poweroff\r\n"
msg_uptime1:
    .asciz "uptime: "
msg_uptime2:
    .asciz " ms\r\n"
msg_pid1:
    .asciz "pid="
msg_unknown1:
    .asciz "unknown command: "
msg_reboot_req:
    .asciz "reboot: asking PID 1 to restart the system\r\n"
msg_poweroff_req:
    .asciz "poweroff: asking PID 1 to shut down\r\n"
msg_ipc_fail:
    .asciz "IPC request to PID 1 failed\r\n"
msg_ipc_reboot:
    .asciz "AINA_REBOOT"
msg_ipc_poweroff:
    .asciz "AINA_POWEROFF"
cmd_help:
    .asciz "help"
cmd_echo:
    .asciz "echo"
cmd_uptime:
    .asciz "uptime"
cmd_pid:
    .asciz "pid"
cmd_exit:
    .asciz "exit"
cmd_reboot:
    .asciz "reboot"
cmd_poweroff:
    .asciz "poweroff"

.section .bss
.balign 8
linebuf:
    .skip 128
sh_len:
    .quad 0
sh_esc:
    .word 0

#endif
