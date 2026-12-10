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
// Commands: help, echo <text>, uptime, pid, exit, reboot, poweroff,
// mount, ls [path], cat <path>, stat <path>, rm <path>, mkdir <path>,
// write <path> <text> (one-line create/truncate write) (#35),
// cp/mv/clock/kill/df/ps, edit <path> (line editor appending to a file),
// calc <expr> (integer expression evaluator) (#55).
// Not yet: pipes/redirection (need fork/pipe syscalls).
// The FS commands use the SYS_AINA_* surface (open 20 / read 21 /
// write 22 / close 23 / fstat 25 / unlink 26 / mkdir 29 / readdir 31);
// init (PID 1) owns SYS_AINA_MOUNT, so `mount` here only probes the
// root open (-EISDIR proves the mount). `ls` defaults to "/" and marks
// directories with a trailing '/'.
// Unknown commands are rejected by name. Line editing: CR/LF ends the line, backspace/DEL
// erase, printable ASCII is echoed, lines cap at 127 chars, and ESC
// sequences (arrow keys etc.) are swallowed — history recall is not
// implemented in this EL0 shell yet (the EL1 kernel shell has it).
//
// Register discipline (same pattern as user/init/svc.S): helpers
// (u_print/u_putdec/u_putc) push/pop x19/x20 and never touch x21-x28;
// the kernel syscall dispatch preserves x19-x24 across svc — x25-x28
// are kernel scratch, so do NOT hold state there across a syscall.
//   x24 = linebuf pointer (set once at _start; must survive handlers),
//   x21-x23 = dispatch state (length / token1 len / arg offset).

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
    adr x0, cmd_mount
    mov x1, #5
    bl tok_eq
    cbnz x0, sh_do_mount
    adr x0, cmd_ls
    mov x1, #2
    bl tok_eq
    cbnz x0, sh_do_ls
    adr x0, cmd_cat
    mov x1, #3
    bl tok_eq
    cbnz x0, sh_do_cat
    adr x0, cmd_stat
    mov x1, #4
    bl tok_eq
    cbnz x0, sh_do_stat
    adr x0, cmd_rm
    mov x1, #2
    bl tok_eq
    cbnz x0, sh_do_rm
    adr x0, cmd_mkdir
    mov x1, #5
    bl tok_eq
    cbnz x0, sh_do_mkdir
    adr x0, cmd_write
    mov x1, #5
    bl tok_eq
    cbnz x0, sh_do_write
    adr x0, cmd_cp
    mov x1, #2
    bl tok_eq
    cbnz x0, sh_do_cp
    adr x0, cmd_mv
    mov x1, #2
    bl tok_eq
    cbnz x0, sh_do_mv
    adr x0, cmd_clock
    mov x1, #5
    bl tok_eq
    cbnz x0, sh_do_clock
    adr x0, cmd_kill
    mov x1, #4
    bl tok_eq
    cbnz x0, sh_do_kill
    adr x0, cmd_df
    mov x1, #2
    bl tok_eq
    cbnz x0, sh_do_df
    adr x0, cmd_ps
    mov x1, #2
    bl tok_eq
    cbnz x0, sh_do_ps
    adr x0, cmd_edit
    mov x1, #4
    bl tok_eq
    cbnz x0, sh_do_edit
    adr x0, cmd_calc
    mov x1, #4
    bl tok_eq
    cbnz x0, sh_do_calc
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

// ---- AINA-FS commands (#35) -------------------------------------------
// All take the rest of the line (arg at linebuf+x23, NUL-terminated) as
// the path (no quoting; spaces in names unsupported). Errors print
// "<cmd>: <path>: err=<signed errno>". Register use: x25-x28 locals,
// preserved across the u_* helpers and syscalls.

// sh_err_report(x0 = "cmd: " prefix, x1 = path, x2 = -errno)
// Prints prefix + path + ": err=" + signed value + CRLF. Returns.
sh_err_report:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    sub sp, sp, #16
    str x2, [sp]                     // errno survives the u_print calls
    mov x19, x0
    mov x20, x1
    mov x0, x19
    bl u_print
    mov x0, x20
    bl u_print
    adr x0, msg_err_mid
    bl u_print
    ldr x0, [sp]
    cmp x0, #0
    b.ge sh_err_pos
    mov w9, #'-'
    mov x10, x0
    mov w0, w9
    bl u_putc
    neg x0, x10
    bl u_putdec
    b sh_err_done
sh_err_pos:
    bl u_putdec
sh_err_done:
    adr x0, msg_crlf
    bl u_print
    add sp, sp, #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// close(fd in x26) — tiny local wrapper (clobbers x0-x2, x8 only).
sh_fs_close:
    mov x0, x26
    mov x8, #23                      // SYS_AINA_CLOSE
    svc #0
    ret

sh_do_mount:
    // Probe: open("/") on a mounted FS fails with -EISDIR (the root
    // resolved but directories cannot be opened) — that proves the
    // mount. -ENODEV means no FS/mount; PID 1 owns SYS_AINA_MOUNT.
    adr x0, str_root
    mov x1, #0                       // O_RDONLY
    mov x8, #20                      // SYS_AINA_OPEN
    svc #0
    cmp x0, #0
    b.ge sh_mount_open_ok
    mov x10, #21
    neg x10, x10                     // -EISDIR
    cmp x0, x10
    b.eq sh_mount_ok
    b sh_mount_fail
sh_mount_open_ok:
    mov x26, x0
    bl sh_fs_close
sh_mount_ok:
    adr x0, msg_mount_ok
    bl u_print
    b sh_prompt
sh_mount_fail:
    mov x27, x0
    adr x0, msg_mount_fail
    adr x1, str_root
    mov x2, x27
    bl sh_err_report
    b sh_prompt

sh_do_ls:
    cmp x23, x21
    b.hs sh_ls_root
    add x25, x24, x23                // path arg
    b sh_ls_go
sh_ls_root:
    adr x25, str_root                // default: "/"
sh_ls_go:
    mov x0, x25
    adr x1, fs_dirbuf
    mov x2, #4096
    mov x8, #31                      // SYS_AINA_READDIR
    svc #0
    cmp x0, #0
    b.lt sh_ls_fail
    mov x26, x0                      // bytes of 64-byte records
    cbz x26, sh_ls_empty
    mov x27, #0                      // record offset
sh_ls_loop:
    cmp x27, x26
    b.hs sh_prompt
    adr x9, fs_dirbuf
    add x28, x9, x27                 // record ptr (name is NUL-padded)
    mov x0, x28
    bl u_print
    adr x9, fs_dirbuf                // reload: u_print clobbers x9
    add x10, x27, #60
    ldr w10, [x9, x10]               // file_type (2 = dir)
    cmp w10, #2
    b.ne sh_ls_no_slash
    mov w0, #0x2F                    // '/'
    bl u_putc
sh_ls_no_slash:
    adr x0, msg_crlf
    bl u_print
    add x27, x27, #64
    b sh_ls_loop
sh_ls_empty:
    adr x0, msg_ls_empty
    bl u_print
    b sh_prompt
sh_ls_fail:
    mov x27, x0
    adr x0, msg_ls1
    mov x1, x25
    mov x2, x27
    bl sh_err_report
    b sh_prompt

sh_do_cat:
    cmp x23, x21
    b.hs sh_cat_usage
    add x25, x24, x23                // path
    mov x0, x25
    mov x1, #0                       // O_RDONLY
    mov x8, #20
    svc #0
    cmp x0, #0
    b.lt sh_cat_open_fail
    mov x26, x0                      // fd
    mov w28, #10                     // last byte seen (LF: none yet)
sh_cat_loop:
    mov x0, x26
    adr x1, fs_iobuf
    mov x2, #256
    mov x8, #21                      // SYS_AINA_READ
    svc #0
    cmp x0, #0
    b.lt sh_cat_read_fail
    cbz x0, sh_cat_done
    mov x27, x0                      // n
    mov x0, #1
    adr x1, fs_iobuf
    mov x2, x27
    mov x8, #1                       // SYS_WRITE to stdout
    svc #0
    adr x9, fs_iobuf
    sub x10, x27, #1
    ldrb w28, [x9, x10]
    b sh_cat_loop
sh_cat_done:
    bl sh_fs_close
    cmp w28, #0x0A
    b.eq sh_prompt
    adr x0, msg_crlf
    bl u_print
    b sh_prompt
sh_cat_open_fail:
    mov x27, x0
    adr x0, msg_cat1
    mov x1, x25
    mov x2, x27
    bl sh_err_report
    b sh_prompt
sh_cat_read_fail:
    mov x27, x0
    bl sh_fs_close
    adr x0, msg_cat1
    mov x1, x25
    mov x2, x27
    bl sh_err_report
    b sh_prompt
sh_cat_usage:
    adr x0, msg_cat_usage
    bl u_print
    b sh_prompt

sh_do_stat:
    cmp x23, x21
    b.hs sh_stat_usage
    add x25, x24, x23                // path
    mov x0, x25
    mov x1, #0
    mov x8, #20
    svc #0
    cmp x0, #0
    b.lt sh_stat_open_fail
    mov x26, x0                      // fd
    mov x0, x26
    adr x1, fs_statbuf
    mov x8, #25                      // SYS_AINA_FSTAT
    svc #0
    cmp x0, #0
    b.lt sh_stat_fstat_fail
    bl sh_fs_close
    adr x0, msg_stat1
    bl u_print
    mov x0, x25
    bl u_print
    adr x0, msg_stat_inode
    bl u_print
    adr x9, fs_statbuf
    ldr x0, [x9]                     // inode
    bl u_putdec
    adr x0, msg_stat_size
    bl u_print
    adr x9, fs_statbuf               // reload: u_print clobbers x9
    ldr x0, [x9, #8]                 // size
    bl u_putdec
    adr x9, fs_statbuf
    ldrh w10, [x9, #20]              // flags (1 = directory)
    cmp w10, #1
    b.eq sh_stat_dir
    adr x0, msg_stat_file
    bl u_print
    b sh_prompt
sh_stat_dir:
    adr x0, msg_stat_dir
    bl u_print
    b sh_prompt
sh_stat_open_fail:
    mov x27, x0
    adr x0, msg_stat1
    mov x1, x25
    mov x2, x27
    bl sh_err_report
    b sh_prompt
sh_stat_fstat_fail:
    mov x27, x0
    bl sh_fs_close
    adr x0, msg_stat1
    mov x1, x25
    mov x2, x27
    bl sh_err_report
    b sh_prompt
sh_stat_usage:
    adr x0, msg_stat_usage
    bl u_print
    b sh_prompt

sh_do_rm:
    cmp x23, x21
    b.hs sh_rm_usage
    add x25, x24, x23                // path
    mov x0, x25
    mov x8, #26                      // SYS_AINA_UNLINK
    svc #0
    cmp x0, #0
    b.lt sh_rm_fail
    adr x0, msg_rm1
    bl u_print
    mov x0, x25
    bl u_print
    adr x0, msg_rm_tail
    bl u_print
    b sh_prompt
sh_rm_fail:
    mov x27, x0
    adr x0, msg_rm1
    mov x1, x25
    mov x2, x27
    bl sh_err_report
    b sh_prompt
sh_rm_usage:
    adr x0, msg_rm_usage
    bl u_print
    b sh_prompt

sh_do_mkdir:
    cmp x23, x21
    b.hs sh_mkdir_usage
    add x25, x24, x23                // path
    mov x0, x25
    mov x1, #0                       // mode 0 -> kernel default 0755|IFDIR
    mov x8, #29                      // SYS_AINA_MKDIR
    svc #0
    cmp x0, #0
    b.lt sh_mkdir_fail
    adr x0, msg_mkdir1
    bl u_print
    mov x0, x25
    bl u_print
    adr x0, msg_mkdir_tail
    bl u_print
    b sh_prompt
sh_mkdir_fail:
    mov x27, x0
    adr x0, msg_mkdir1
    mov x1, x25
    mov x2, x27
    bl sh_err_report
    b sh_prompt
sh_mkdir_usage:
    adr x0, msg_mkdir_usage
    bl u_print
    b sh_prompt

sh_do_write:
    cmp x23, x21
    b.hs sh_write_usage
    mov x25, x23
sh_wr_scan:
    cmp x25, x21
    b.hs sh_wr_textstart
    ldrb w9, [x24, x25]
    cmp w9, #0x20
    b.eq sh_wr_split
    cmp w9, #0x09
    b.eq sh_wr_split
    add x25, x25, #1
    b sh_wr_scan
sh_wr_split:
    strb wzr, [x24, x25]             // terminate the path token
    add x25, x25, #1
sh_wr_skip:
    cmp x25, x21
    b.hs sh_wr_textstart
    ldrb w9, [x24, x25]
    cmp w9, #0x20
    b.eq sh_wr_skip_adv
    cmp w9, #0x09
    b.ne sh_wr_textstart
sh_wr_skip_adv:
    add x25, x25, #1
    b sh_wr_skip
sh_wr_textstart:
    add x26, x24, x23                // path (NUL-terminated at split or EOL)
    add x27, x24, x25                // text (may be empty)
    mov x0, x26
    mov x1, #0x241                   // O_WRONLY|O_CREAT|O_TRUNC
    mov x8, #20
    svc #0
    cmp x0, #0
    b.lt sh_wr_open_fail
    mov x28, x0                      // fd
    mov x9, #0                       // strlen(text)
sh_wr_len:
    ldrb w10, [x27, x9]
    cbz w10, sh_wr_have_len
    add x9, x9, #1
    b sh_wr_len
sh_wr_have_len:
    mov x0, x28
    mov x1, x27
    mov x2, x9
    mov x8, #22                      // SYS_AINA_WRITE
    svc #0
    cmp x0, #0
    b.lt sh_wr_write_fail
    mov x26, x28
    bl sh_fs_close
    adr x0, msg_write1
    bl u_print
    add x0, x24, x23
    bl u_print
    adr x0, msg_ok_tail
    bl u_print
    b sh_prompt
sh_wr_open_fail:
    mov x27, x0
    adr x0, msg_write1
    add x1, x24, x23
    mov x2, x27
    bl sh_err_report
    b sh_prompt
sh_wr_write_fail:
    mov x27, x0
    mov x26, x28
    bl sh_fs_close
    adr x0, msg_write1
    add x1, x24, x23
    mov x2, x27
    bl sh_err_report
    b sh_prompt
sh_write_usage:
    adr x0, msg_write_usage
    bl u_print
    b sh_prompt

// ---- cp/mv/clock/kill (#55) --------------------------------------------

// sh_split_two: split the arg (linebuf+x23) into two whitespace tokens.
// NUL-terminates token1 in place. Returns x26 = tok1 ptr, x27 = tok2 ptr
// (rest of line), x28 = 1 if tok2 is non-empty else 0. Clobbers x9-x11, x25;
// preserves x21-x24 (x23 read-only). Caller ensures the arg is non-empty.
sh_split_two:
    mov x25, x23
1:
    cmp x25, x21
    b.hs 2f
    ldrb w9, [x24, x25]
    cmp w9, #0x20
    b.eq 3f
    cmp w9, #0x09
    b.eq 3f
    add x25, x25, #1
    b 1b
3:
    strb wzr, [x24, x25]
    add x25, x25, #1
4:
    cmp x25, x21
    b.hs 2f
    ldrb w9, [x24, x25]
    cmp w9, #0x20
    b.eq 5f
    cmp w9, #0x09
    b.ne 2f
5:
    add x25, x25, #1
    b 4b
2:
    add x26, x24, x23
    add x27, x24, x25
    mov x28, #0
    cmp x25, x21
    b.hs 6f
    ldrb w9, [x27]
    cbz w9, 6f
    mov x28, #1
6:
    ret

sh_do_cp:
    cmp x23, x21
    b.hs sh_cp_usage
    bl sh_split_two
    cbz x28, sh_cp_usage
    mov x0, x26
    mov x1, #0                       // O_RDONLY
    mov x8, #20
    svc #0
    cmp x0, #0
    b.lt sh_cp_src_fail
    mov x28, x0                      // src fd
    mov x0, x27
    mov x1, #0x241                   // O_WRONLY|O_CREAT|O_TRUNC
    mov x8, #20
    svc #0
    cmp x0, #0
    b.lt sh_cp_dst_fail
    mov x25, x0                      // dst fd
sh_cp_loop:
    mov x0, x28
    adr x1, fs_iobuf
    mov x2, #256
    mov x8, #21                      // SYS_AINA_READ
    svc #0
    cmp x0, #0
    b.lt sh_cp_read_fail
    cbz x0, sh_cp_done
    mov x23, x0                      // n (x23 free after the split)
    mov x0, x25
    adr x1, fs_iobuf
    mov x2, x23
    mov x8, #22                      // SYS_AINA_WRITE
    svc #0
    cmp x0, #0
    b.lt sh_cp_write_fail
    cmp x0, x23
    b.ne sh_cp_short_write
    b sh_cp_loop
sh_cp_done:
    mov x0, x28
    mov x8, #23
    svc #0
    mov x0, x25
    mov x8, #23
    svc #0
    adr x0, msg_cp1
    bl u_print
    mov x0, x26
    bl u_print
    adr x0, msg_arrow
    bl u_print
    mov x0, x27
    bl u_print
    adr x0, msg_ok_tail
    bl u_print
    b sh_prompt
sh_cp_src_fail:
    mov x23, x0
    adr x0, msg_cp1
    mov x1, x26
    mov x2, x23
    bl sh_err_report
    b sh_prompt
sh_cp_dst_fail:
    mov x23, x0
    mov x0, x28
    mov x8, #23
    svc #0
    adr x0, msg_cp1
    mov x1, x27
    mov x2, x23
    bl sh_err_report
    b sh_prompt
sh_cp_read_fail:
    mov x23, x0
    mov x0, x28
    mov x8, #23
    svc #0
    mov x0, x25
    mov x8, #23
    svc #0
    adr x0, msg_cp1
    mov x1, x26
    mov x2, x23
    bl sh_err_report
    b sh_prompt
sh_cp_write_fail:
    mov x23, x0
    b sh_cp_write_report
sh_cp_short_write:
    mov x23, #-5                     // -EIO: short write
sh_cp_write_report:
    mov x0, x28
    mov x8, #23
    svc #0
    mov x0, x25
    mov x8, #23
    svc #0
    adr x0, msg_cp1
    mov x1, x27
    mov x2, x23
    bl sh_err_report
    b sh_prompt
sh_cp_usage:
    adr x0, msg_cp_usage
    bl u_print
    b sh_prompt

sh_do_mv:
    cmp x23, x21
    b.hs sh_mv_usage
    bl sh_split_two
    cbz x28, sh_mv_usage
    mov x0, x26
    mov x1, x27
    mov x8, #30                      // SYS_AINA_RENAME
    svc #0
    cmp x0, #0
    b.lt sh_mv_fail
    adr x0, msg_mv1
    bl u_print
    mov x0, x26
    bl u_print
    adr x0, msg_arrow
    bl u_print
    mov x0, x27
    bl u_print
    adr x0, msg_ok_tail
    bl u_print
    b sh_prompt
sh_mv_fail:
    mov x23, x0
    adr x0, msg_mv1
    mov x1, x26
    mov x2, x23
    bl sh_err_report
    b sh_prompt
sh_mv_usage:
    adr x0, msg_mv_usage
    bl u_print
    b sh_prompt

sh_do_clock:
    mov x8, #8                       // SYS_TIME: monotonic ns
    svc #0
    movz x9, #0xCA00                 // 1e9 ns per second (0x3B9ACA00)
    movk x9, #0x3B9A, lsl #16
    udiv x25, x0, x9                 // total seconds since boot
    mov x9, #3600
    udiv x26, x25, x9                // hours
    msub x27, x26, x9, x25           // remainder seconds
    mov x9, #60
    udiv x28, x27, x9                // minutes (temp)
    msub x10, x28, x9, x27           // seconds remainder
    mov x27, x28                     // minutes
    mov x28, x10                     // seconds
    adr x0, msg_clock1
    bl u_print
    mov x0, x26
    bl u_putdec
    adr x0, msg_colon
    bl u_print
    mov x0, x27
    bl u_putdec
    adr x0, msg_colon
    bl u_print
    mov x0, x28
    bl u_putdec
    adr x0, msg_clock_tail
    bl u_print
    b sh_prompt

sh_do_kill:
    cmp x23, x21
    b.hs sh_kill_usage
    mov x25, x23
    mov x26, #0                      // pid value
    mov x27, #0                      // digits consumed
sh_kill_parse:
    cmp x25, x21
    b.hs sh_kill_have
    ldrb w9, [x24, x25]
    sub w10, w9, #48
    cmp w10, #9
    b.hi sh_kill_have
    cmp x26, #999
    b.hi sh_kill_have                // clamp: stop accumulating
    mov x11, #10
    mul x26, x26, x11
    add x26, x26, x10
    add x27, x27, #1
    add x25, x25, #1
    b sh_kill_parse
sh_kill_have:
    cbz x27, sh_kill_usage
    mov x0, x26
    mov x8, #17                      // SYS_KILL (pid only; no signal)
    svc #0
    cmp x0, #0
    b.lt sh_kill_fail
    adr x0, msg_kill1
    bl u_print
    add x0, x24, x23
    bl u_print
    adr x0, msg_ok_tail
    bl u_print
    b sh_prompt
sh_kill_fail:
    mov x2, x0
    add x1, x24, x23
    adr x0, msg_kill1
    bl sh_err_report
    b sh_prompt
sh_kill_usage:
    adr x0, msg_kill_usage
    bl u_print
    b sh_prompt

// ---- df/ps (#55) -----------------------------------------------------------
// df: SYS_AINA_STATFS (32) into fs_statfsbuf (64 bytes):
//   +16 f_blocks, +24 f_bfree, +32 f_files, +40 f_ffree (u64 each).
// ps: SYS_TASK_LIST (33) into fs_taskbuf (8 x {pid,state,ppid} u32 = 96
// bytes); returns the number of non-UNUSED tasks. State names follow
// kernel/sched/sched.S (0 unused, 1 running, 2 ready, 3 idle, 4 exited,
// 5 sleeping).

sh_do_df:
    adr x0, fs_statfsbuf
    mov x8, #32                      // SYS_AINA_STATFS
    svc #0
    cmp x0, #0
    b.lt sh_df_fail
    adr x0, msg_df1
    bl u_print
    adr x9, fs_statfsbuf
    ldr x0, [x9, #16]                // f_blocks
    bl u_putdec
    adr x0, msg_df_free
    bl u_print
    adr x9, fs_statfsbuf             // reload: u_print clobbers x9
    ldr x0, [x9, #24]                // f_bfree
    bl u_putdec
    adr x0, msg_df_inodes
    bl u_print
    adr x9, fs_statfsbuf
    ldr x0, [x9, #32]                // f_files
    bl u_putdec
    adr x0, msg_df_freeino
    bl u_print
    adr x9, fs_statfsbuf
    ldr x0, [x9, #40]                // f_ffree
    bl u_putdec
    adr x0, msg_crlf
    bl u_print
    b sh_prompt
sh_df_fail:
    mov x2, x0
    adr x1, str_empty
    adr x0, msg_dferr
    bl sh_err_report
    b sh_prompt

sh_do_ps:
    // x23/x24 are live across dispatch (arg offset / linebuf ptr): save them.
    stp x23, x24, [sp, #-16]!
    adr x0, fs_taskbuf
    mov x8, #33                      // SYS_TASK_LIST
    svc #0
    cmp x0, #0
    b.lt sh_ps_fail
    mov x23, x0                      // task count (x19-x24 survive svc;
                                     // x25-x28 are kernel scratch)
    adr x0, msg_ps_header
    bl u_print
    mov x24, #0                      // i
sh_ps_loop:
    cmp x24, x23
    b.hs sh_ps_done
    // Record offset 12*i recomputed before every field: x9/x10 are
    // clobbered by the helpers, and no register above x24 survives svc.
    mov x9, x24
    add x9, x9, x24                  // 2i
    add x9, x9, x24                  // 3i
    lsl x9, x9, #2                   // 12i
    adr x10, fs_taskbuf
    add x10, x10, x9
    ldr w0, [x10]                    // pid
    bl u_putdec
    adr x0, msg_ps_sep
    bl u_print
    mov x9, x24
    add x9, x9, x24
    add x9, x9, x24
    lsl x9, x9, #2
    adr x10, fs_taskbuf
    add x10, x10, x9
    ldr w0, [x10, #8]                // ppid
    bl u_putdec
    adr x0, msg_ps_sep
    bl u_print
    mov x9, x24
    add x9, x9, x24
    add x9, x9, x24
    lsl x9, x9, #2
    adr x10, fs_taskbuf
    add x10, x10, x9
    ldr w0, [x10, #4]                // state
    bl sh_ps_state
    adr x0, msg_crlf
    bl u_print
    add x24, x24, #1
    b sh_ps_loop
sh_ps_done:
    ldp x23, x24, [sp], #16
    b sh_prompt
sh_ps_fail:
    mov x2, x0
    adr x1, str_empty
    adr x0, msg_pserr
    bl sh_err_report
    ldp x23, x24, [sp], #16
    b sh_prompt

// sh_ps_state(w0 = TCB state) — print the state name; returns via u_print.
sh_ps_state:
    cmp w0, #0
    b.eq 1f
    cmp w0, #1
    b.eq 2f
    cmp w0, #2
    b.eq 3f
    cmp w0, #3
    b.eq 4f
    cmp w0, #4
    b.eq 5f
    cmp w0, #5
    b.eq 6f
    adr x0, msg_ps_st_unknown
    b sh_ps_print_ret
1:
    adr x0, msg_ps_st_unused
    b sh_ps_print_ret
2:
    adr x0, msg_ps_st_running
    b sh_ps_print_ret
3:
    adr x0, msg_ps_st_ready
    b sh_ps_print_ret
4:
    adr x0, msg_ps_st_idle
    b sh_ps_print_ret
5:
    adr x0, msg_ps_st_exited
    b sh_ps_print_ret
6:
    adr x0, msg_ps_st_sleeping
sh_ps_print_ret:
    // Tail-call (not bl+ret): x30 still holds sh_ps_state's return address;
    // a bl here would overwrite it with the address of the following ret,
    // making that ret branch to itself forever.
    b u_print

// ---- edit/calc (#55) -------------------------------------------------------
// edit <path>: truncate/create the file, then read console lines into
// editbuf and append each (plus LF) via SYS_AINA_WRITE; an empty line
// (or console EOF) finishes. All loop state lives in BSS (edit_len /
// edit_fd / edit_path / edit_err), so nothing depends on a register
// surviving svc or a helper call.

sh_do_edit:
    cmp x23, x21
    b.hs sh_edit_usage
    add x9, x24, x23                 // path (NUL-terminated at EOL)
    adr x10, edit_path
    str x9, [x10]
    adr x10, sh_esc
    str wzr, [x10]                   // reset ESC-sequence swallow
    mov x0, x9
    mov x1, #0x241                   // O_WRONLY|O_CREAT|O_TRUNC
    mov x8, #20                      // SYS_AINA_OPEN
    svc #0
    cmp x0, #0
    b.lt sh_edit_open_fail
    adr x9, edit_fd
    str x0, [x9]
    adr x0, msg_edit1
    bl u_print
    adr x9, edit_path
    ldr x0, [x9]
    bl u_print
    adr x0, msg_edit_hint
    bl u_print
    b sh_edit_newline
sh_edit_open_fail:
    mov x2, x0                       // errno (sh_err_report saves x2 first)
    adr x9, edit_path
    ldr x1, [x9]
    adr x0, msg_edit1
    bl sh_err_report
    b sh_prompt
sh_edit_usage:
    adr x0, msg_edit_usage
    bl u_print
    b sh_prompt
sh_edit_newline:
    adr x9, edit_len
    str xzr, [x9]
sh_edit_rd:
    mov x0, #0                       // fd 0 (stdin)
    mov x1, sp                       // byte scratch at [sp] (see _start)
    mov x2, #1
    mov x8, #5                       // SYS_READ (blocking)
    svc #0
    cmp x0, #1
    b.ne sh_edit_finish              // EOF/error: finish gracefully
    ldrb w9, [sp]
    adr x11, sh_esc                  // swallow ESC sequences (like sh_readloop)
    ldr w10, [x11]
    cbz w10, 1f
    sub w10, w10, #1
    str w10, [x11]
    b sh_edit_rd
1:
    cmp w9, #0x1B
    b.ne 2f
    mov w10, #2
    str w10, [x11]
    b sh_edit_rd
2:
    cmp w9, #0x0D
    b.eq sh_edit_eol
    cmp w9, #0x0A
    b.eq sh_edit_eol
    cmp w9, #0x7F
    b.eq sh_edit_bs
    cmp w9, #0x08
    b.eq sh_edit_bs
    cmp w9, #0x20
    b.lo sh_edit_rd                  // other controls: ignore
    adr x10, edit_len
    ldr x11, [x10]
    cmp x11, #127
    b.hs sh_edit_rd                  // line full (buf has a slot for LF)
    adr x12, editbuf
    strb w9, [x12, x11]
    add x11, x11, #1
    str x11, [x10]
    mov x0, x9
    bl u_putc                        // echo
    b sh_edit_rd
sh_edit_bs:
    adr x10, edit_len
    ldr x11, [x10]
    cbz x11, sh_edit_rd
    sub x11, x11, #1
    str x11, [x10]
    adr x0, msg_backspace
    bl u_print
    b sh_edit_rd
sh_edit_eol:
    adr x0, msg_crlf                 // echo the newline first
    bl u_print
    adr x10, edit_len
    ldr x11, [x10]
    cbz x11, sh_edit_finish          // empty line ends the edit
    adr x12, editbuf
    mov w13, #0x0A                   // LF terminator appended in-buffer
    strb w13, [x12, x11]
    add x11, x11, #1                 // total bytes (line + LF)
    adr x9, edit_fd
    ldr x0, [x9]
    adr x1, editbuf
    mov x2, x11
    mov x8, #22                      // SYS_AINA_WRITE
    svc #0
    cmp x0, #0
    b.ge sh_edit_newline
    adr x9, edit_err
    str x0, [x9]
    b sh_edit_write_fail
sh_edit_finish:
    adr x9, edit_fd
    ldr x0, [x9]
    mov x8, #23                      // SYS_AINA_CLOSE
    svc #0
    adr x0, msg_edit1
    bl u_print
    adr x9, edit_path
    ldr x0, [x9]
    bl u_print
    adr x0, msg_ok_tail
    bl u_print
    b sh_prompt
sh_edit_write_fail:
    adr x9, edit_fd
    ldr x0, [x9]
    mov x8, #23                      // SYS_AINA_CLOSE
    svc #0
    adr x9, edit_err
    ldr x2, [x9]
    adr x9, edit_path
    ldr x1, [x9]
    adr x0, msg_edit1
    bl sh_err_report
    b sh_prompt

// calc <expr> (#55) — integer expression evaluator (recursive descent).
//   expr   := term (('+' | '-') term)*
//   term   := factor (('*' | '/' | '%') factor)*
//   factor := number | '(' expr ')' | ('-' | '+') factor
// State in BSS: calc_ptr (cursor into linebuf), calc_err (0 ok,
// 1 syntax, 2 div-by-zero), calc_depth (recursion guard, max 16).
// Values return in x0; x19/x20 are the only registers held across
// calc_* calls (each function pushes/pops them). Overflow wraps.

sh_do_calc:
    cmp x23, x21
    b.hs sh_calc_usage
    adr x9, calc_ptr
    str x23, [x9]
    adr x9, calc_err
    str xzr, [x9]
    adr x9, calc_depth
    str xzr, [x9]
    bl calc_expr                     // x0 = value
    mov x19, x0
    bl calc_skip
    adr x9, calc_err
    ldr x10, [x9]
    cbnz x10, sh_calc_report_err
    adr x9, calc_ptr
    ldr x10, [x9]
    cmp x10, x21
    b.ne sh_calc_syntax              // trailing garbage
    adr x0, msg_calc1
    bl u_print
    mov x0, x19
    cmp x0, #0
    b.ge sh_calc_pos
    mov w0, #'-'
    bl u_putc
    neg x0, x19
sh_calc_pos:
    bl u_putdec
    adr x0, msg_crlf
    bl u_print
    b sh_prompt
sh_calc_report_err:
    cmp x10, #2
    b.eq sh_calc_div0
sh_calc_syntax:
    adr x0, msg_calc_syn
    bl u_print
    b sh_prompt
sh_calc_div0:
    adr x0, msg_calc_div0
    bl u_print
    b sh_prompt
sh_calc_usage:
    adr x0, msg_calc_usage
    bl u_print
    b sh_prompt

// calc_skip: advance calc_ptr past spaces/tabs. Leaf; clobbers x9-x11.
calc_skip:
1:
    adr x9, calc_ptr
    ldr x10, [x9]
    cmp x10, x21
    b.hs 2f
    add x11, x24, x10
    ldrb w11, [x11]
    cmp w11, #0x20
    b.eq 3f
    cmp w11, #0x09
    b.ne 2f
3:
    add x10, x10, #1
    str x10, [x9]
    b 1b
2:
    ret

// calc_err_set(x0 = code): record the first error only. Leaf.
calc_err_set:
    adr x9, calc_err
    ldr x10, [x9]
    cbnz x10, 1f
    str x0, [x9]
1:
    ret

// calc_expr -> x0. Preserves x19/x20.
calc_expr:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    bl calc_term
    mov x19, x0                      // lhs accumulator
calc_expr_loop:
    bl calc_skip
    adr x9, calc_ptr
    ldr x10, [x9]
    cmp x10, x21
    b.hs calc_expr_done
    add x11, x24, x10
    ldrb w11, [x11]
    cmp w11, #'+'
    b.eq calc_expr_add
    cmp w11, #'-'
    b.eq calc_expr_sub
    b calc_expr_done
calc_expr_add:
    add x10, x10, #1
    str x10, [x9]                    // consume '+'
    bl calc_term
    add x19, x19, x0
    b calc_expr_loop
calc_expr_sub:
    add x10, x10, #1
    str x10, [x9]                    // consume '-'
    bl calc_term
    sub x19, x19, x0
    b calc_expr_loop
calc_expr_done:
    mov x0, x19
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// calc_term -> x0. Preserves x19/x20.
calc_term:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    bl calc_factor
    mov x19, x0                      // lhs
calc_term_loop:
    bl calc_skip
    adr x9, calc_ptr
    ldr x10, [x9]
    cmp x10, x21
    b.hs calc_term_done
    add x11, x24, x10
    ldrb w11, [x11]
    cmp w11, #'*'
    b.eq calc_term_mul
    cmp w11, #'/'
    b.eq calc_term_div
    cmp w11, #'%'
    b.eq calc_term_mod
    b calc_term_done
calc_term_mul:
    add x10, x10, #1
    str x10, [x9]
    bl calc_factor
    mul x19, x19, x0
    b calc_term_loop
calc_term_div:
    add x10, x10, #1
    str x10, [x9]
    bl calc_factor
    cbz x0, calc_term_div0
    sdiv x19, x19, x0
    b calc_term_loop
calc_term_mod:
    add x10, x10, #1
    str x10, [x9]
    bl calc_factor
    cbz x0, calc_term_div0
    sdiv x20, x19, x0                // x20 = lhs / rhs (trunc toward zero)
    msub x19, x20, x0, x19           // lhs - q*rhs
    b calc_term_loop
calc_term_div0:
    mov w0, #2
    bl calc_err_set
    b calc_term_done                 // value ignored: calc_err is set
calc_term_done:
    mov x0, x19
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// calc_factor -> x0. Preserves x19/x20.
calc_factor:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    adr x9, calc_err
    ldr x10, [x9]
    cbnz x10, calc_factor_zero       // already errored: unwind fast
    adr x9, calc_depth
    ldr x10, [x9]
    cmp x10, #16
    b.hs calc_factor_syn             // nesting too deep (before ++)
    add x10, x10, #1
    str x10, [x9]
    bl calc_skip
    adr x9, calc_ptr
    ldr x10, [x9]
    cmp x10, x21
    b.hs calc_factor_syn_pop         // EOL where a value was expected
    add x11, x24, x10
    ldrb w11, [x11]
    cmp w11, #'('
    b.eq calc_factor_paren
    cmp w11, #'-'
    b.eq calc_factor_neg
    cmp w11, #'+'
    b.eq calc_factor_pos
    sub w12, w11, #'0'
    cmp w12, #9
    b.ls calc_factor_num
    b calc_factor_syn_pop
calc_factor_paren:
    add x10, x10, #1
    str x10, [x9]                    // consume '('
    bl calc_expr
    mov x19, x0
    bl calc_skip
    adr x9, calc_ptr
    ldr x10, [x9]
    cmp x10, x21
    b.hs calc_factor_syn_pop
    add x11, x24, x10
    ldrb w11, [x11]
    cmp w11, #')'
    b.ne calc_factor_syn_pop
    add x10, x10, #1
    str x10, [x9]                    // consume ')'
    mov x0, x19
    b calc_factor_out
calc_factor_neg:
    add x10, x10, #1
    str x10, [x9]                    // consume '-'
    bl calc_factor
    neg x0, x0
    b calc_factor_out
calc_factor_pos:
    add x10, x10, #1
    str x10, [x9]                    // consume '+'
    bl calc_factor
    b calc_factor_out
calc_factor_num:
    mov x19, #0                      // accumulator
calc_factor_digits:
    adr x9, calc_ptr
    ldr x10, [x9]
    cmp x10, x21
    b.hs calc_factor_num_done
    add x11, x24, x10
    ldrb w11, [x11]
    sub w12, w11, #'0'
    cmp w12, #9
    b.hi calc_factor_num_done
    mov x20, #10
    mul x19, x19, x20
    add x19, x19, x12
    add x10, x10, #1
    str x10, [x9]
    b calc_factor_digits
calc_factor_num_done:
    mov x0, x19
    b calc_factor_out
calc_factor_syn:
    mov w0, #1
    bl calc_err_set
calc_factor_zero:
    mov x0, #0
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
calc_factor_syn_pop:
    mov w0, #1
    bl calc_err_set
    mov x0, #0
calc_factor_out:
    adr x9, calc_depth
    ldr x10, [x9]
    sub x10, x10, #1
    str x10, [x9]
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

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
    .asciz "commands: help echo uptime pid exit reboot poweroff mount ls cat stat rm mkdir write cp mv clock kill df ps edit calc\r\n"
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
cmd_mount:
    .asciz "mount"
cmd_ls:
    .asciz "ls"
cmd_cat:
    .asciz "cat"
cmd_stat:
    .asciz "stat"
cmd_rm:
    .asciz "rm"
cmd_mkdir:
    .asciz "mkdir"
cmd_write:
    .asciz "write"
cmd_cp:
    .asciz "cp"
cmd_mv:
    .asciz "mv"
cmd_clock:
    .asciz "clock"
cmd_kill:
    .asciz "kill"
cmd_df:
    .asciz "df"
cmd_ps:
    .asciz "ps"
cmd_edit:
    .asciz "edit"
cmd_calc:
    .asciz "calc"
str_root:
    .asciz "/"
msg_mount_ok:
    .asciz "mount: aina-fs mounted at / (owned by init)\r\n"
msg_mount_fail:
    .asciz "mount: "
msg_err_mid:
    .asciz ": err="
msg_ls1:
    .asciz "ls: "
msg_ls_empty:
    .asciz "(empty)\r\n"
msg_cat1:
    .asciz "cat: "
msg_cat_usage:
    .asciz "cat: usage: cat <path>\r\n"
msg_stat1:
    .asciz "stat: "
msg_stat_inode:
    .asciz " inode="
msg_stat_size:
    .asciz " size="
msg_stat_dir:
    .asciz " dir\r\n"
msg_stat_file:
    .asciz " file\r\n"
msg_stat_usage:
    .asciz "stat: usage: stat <path>\r\n"
msg_rm1:
    .asciz "rm: "
msg_rm_tail:
    .asciz " removed\r\n"
msg_rm_usage:
    .asciz "rm: usage: rm <path>\r\n"
msg_mkdir1:
    .asciz "mkdir: "
msg_mkdir_tail:
    .asciz " created\r\n"
msg_mkdir_usage:
    .asciz "mkdir: usage: mkdir <path>\r\n"
msg_write1:
    .asciz "write: "
msg_ok_tail:
    .asciz " ok\r\n"
msg_write_usage:
    .asciz "write: usage: write <path> <text>\r\n"
msg_cp1:
    .asciz "cp: "
msg_cp_usage:
    .asciz "cp: usage: cp <src> <dst>\r\n"
msg_mv1:
    .asciz "mv: "
msg_mv_usage:
    .asciz "mv: usage: mv <src> <dst>\r\n"
msg_arrow:
    .asciz " -> "
msg_clock1:
    .asciz "clock: "
msg_colon:
    .asciz ":"
msg_clock_tail:
    .asciz " (since boot)\r\n"
msg_kill1:
    .asciz "kill: "
msg_kill_usage:
    .asciz "kill: usage: kill <pid>\r\n"
msg_df1:
    .asciz "df: blocks="
msg_df_free:
    .asciz " free="
msg_df_inodes:
    .asciz " inodes="
msg_df_freeino:
    .asciz " free_inodes="
msg_dferr:
    .asciz "df"
msg_pserr:
    .asciz "ps"
str_empty:
    .asciz ""
msg_ps_header:
    .asciz "pid ppid state\r\n"
msg_ps_sep:
    .asciz " "
msg_ps_st_unused:
    .asciz "unused"
msg_ps_st_running:
    .asciz "running"
msg_ps_st_ready:
    .asciz "ready"
msg_ps_st_idle:
    .asciz "idle"
msg_ps_st_exited:
    .asciz "exited"
msg_ps_st_sleeping:
    .asciz "sleeping"
msg_ps_st_unknown:
    .asciz "?"
msg_edit1:
    .asciz "edit: "
msg_edit_hint:
    .asciz " (empty line to finish)\r\n"
msg_edit_usage:
    .asciz "edit: usage: edit <path>\r\n"
msg_calc1:
    .asciz "calc: "
msg_calc_usage:
    .asciz "calc: usage: calc <expr>\r\n"
msg_calc_syn:
    .asciz "calc: syntax error\r\n"
msg_calc_div0:
    .asciz "calc: division by zero\r\n"

.section .bss
.balign 8
linebuf:
    .skip 128
fs_iobuf:
    .skip 256
fs_statbuf:
    .skip 32
fs_dirbuf:
    .skip 4096
fs_statfsbuf:
    .skip 64
fs_taskbuf:
    .skip 96
sh_len:
    .quad 0
sh_esc:
    .word 0
editbuf:
    .skip 128
edit_len:
    .quad 0
edit_fd:
    .quad 0
edit_path:
    .quad 0
edit_err:
    .quad 0
calc_ptr:
    .quad 0
calc_err:
    .quad 0
calc_depth:
    .quad 0

#endif
