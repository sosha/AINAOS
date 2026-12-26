// user/init/init.S — init as PID 1: startup and service supervision (#53).
//
// The first user process (EL0; see docs/hardware/init.md). On entry it:
//
//   1. probes the AINA-FS mount syscall (18) — reserved number, currently
//      -ENODEV until the FS syscall surface lands with the AINA-FS slice;
//   2. mounts AINA-FS via SYS_AINA_MOUNT (19) from the "cache" partition,
//      then reads /init.conf via SYS_AINA_OPEN/READ/CLOSE (20/21/23),
//      logs its contents and parses `service <name>` lines into the
//      service table (compiled-in svc-a..d defaults when the file is
//      missing or has no service lines);
//   3. spawns table services in order, which init supervises for the whole
//      boot: whenever the service exits — cleanly, by fault (139) or by
//      kill (137) — init reaps it via SYS_WAIT (15), logs the status and
//      advances to the next table entry, wrapping forever on the
//      default-boot variant. Spawning first tries the AINA-FS path
//      /bin/<name> (init_try_fs_load; a name starting with '/' is used as a
//      literal path) and falls back to the embedded images (sh/svc) when
//      the file is absent, unreadable, oversized or rejected by SYS_EXEC;
//   4. reaps orphaned grandchildren adopted by PID 1 (kernel reparenting,
//      sched.S task_exit): svc spawns gc and exits, gc's ppid becomes 1,
//      and init's wait(-1) collects it — orphans never accumulate.
//   5. between services, polls its IPC mailbox non-blockingly
//      (init_poll_ipc): a service that queued a shutdown request before
//      exiting (the EL0 shell's reboot/poweroff send "AINA_REBOOT" /
//      "AINA_POWEROFF" to PID 1, then exit) is acted on via the PID-1-only
//      SYS_REBOOT/SYS_POWEROFF (27/28). There is no signal path by design:
//      requests take effect at service boundaries.
//
// AI runtime (#56): independently of the sequential table, init spawns
// the EL0 LLM daemon ("aiinfer") at startup via SYS_AI_START and
// respawns it from the orphan reaper if it exits -- the shell/Harness
// only ever query it over IPC, so a crashed model never wedges the
// phone or the shell. Future AI services (memory/indexing, tools,
// permissions) register the same way as detached supervised children.
//
// The service table comes from /init.conf (`service <name>` lines, #53)
// with the compiled-in svc-a..d sequence as the fallback when the file is
// unavailable or has no service lines. A table entry named "sh" execs the
// embedded EL0 shell (user/sh/sh.S); other names exec the svc image.
// Default-boot builds define INIT_LOOP_DEFAULT: the fallback table is
// then just {sh} and supervision wraps/respawns forever instead of
// draining to PASS+exit (PID 1 must never exit on the default boot).
//
// Supervisor state lives in helper-safe registers across syscalls (the
// kernel preserves x21-x28; u_print/u_putdec only touch x19/x20):
//   x25 = current service pid, x26 = restart count (= next table index),
//   x27 = kill-armed flag, x21 = service table ptr, x22 = table count,
//   x24 = last reaped pid, x23 = last exit status, x28 = &status scratch.

#ifdef INIT_USER_BUILD

.section .text
.align 4
.global _start
_start:
    mov x26, #0                  // restarts
    mov x27, #0                  // kill-armed (svc-c)
    mov x25, #0                  // svc pid

    mov x8, #7                   // getpid: must be 1
    svc #0
    cmp x0, #1
    b.eq 1f
    adr x0, msg_init_warn
    bl u_print
1:
    adr x0, msg_init_online
    bl u_print

    // Filesystem probe: SYS_MOUNT (18) is reserved; today it returns
    // -ENODEV because the AINA-FS syscall surface has not landed (#53).
    mov x8, #18
    svc #0
    cmp x0, #0
    b.lt 2f
    adr x0, msg_mount_ok
    bl u_print
    b 3f
2:
    adr x0, msg_mount_deferred
    bl u_print
3:
    // AINA-FS mount: SYS_AINA_MOUNT (19) mounts the cache partition (#53).
    mov x8, #19
    svc #0
    cmp x0, #0
    b.lt 6f
#ifdef AFS_OVERLAY_SELFTEST
    // Test image: lower root inode 2, upper directory inode 4. Exercise
    // nested copy-up/create, merged readdir, file rename, and lower rmdir.
    mov x0, #2
    mov x1, #4
    mov x8, #39
    svc #0
    cmp x0, #0
    b.eq ovl_selftest_mounted
    mov x19, x0
    adr x0, msg_ovl_mount_rc
    bl u_print
    mov x0, x19
    bl u_putdec
    adr x0, msg_ovl_nl
    bl u_print
    b ovl_selftest_fail
ovl_selftest_mounted:
    adr x0, msg_ovl_step_mount
    bl u_print
    sub sp, sp, #4096
    adr x0, path_ovl_new
    mov x1, #65                    // O_WRONLY | O_CREAT
    mov x8, #20
    svc #0
    cmp x0, #0
    b.lt ovl_selftest_fail_stack
    mov x19, x0
    mov x8, #23                      // close(fd): x0 already holds it
    svc #0
    cmp x0, #0
    b.ne ovl_selftest_fail_stack
    adr x0, msg_ovl_step_create
    bl u_print
    adr x0, msg_ovl_step_rename
    bl u_print
    adr x0, path_ovl_old
    adr x1, path_ovl_moved
    mov x8, #30
    svc #0
    cmp x0, #0
    b.ne ovl_selftest_fail_stack
    adr x0, msg_ovl_step_rmdir
    bl u_print
    adr x0, path_ovl_empty
    mov x8, #40
    svc #0
    cmp x0, #0
    b.ne ovl_selftest_fail_stack
    adr x0, path_ovl_old
    mov x1, #0
    mov x8, #20
    svc #0
    cmp x0, #0
    b.ge ovl_selftest_fail_stack
    adr x0, path_ovl_moved
    mov x1, #0
    mov x8, #20
    svc #0
    cmp x0, #0
    b.lt ovl_selftest_fail_stack
    mov x8, #23                      // close(fd): x0 already holds it
    svc #0
    cmp x0, #0
    b.ne ovl_selftest_fail_stack
    adr x0, path_ovl_empty
    mov x1, #0
    mov x8, #20
    svc #0
    cmp x0, #0
    b.ge ovl_selftest_fail_stack
    adr x0, path_ovl_nested
    mov x1, sp
    mov x2, #4096
    mov x8, #31
    svc #0
    cmp x0, #0
    b.lt ovl_selftest_fail_stack
    add sp, sp, #4096
    adr x0, msg_ovl_pass
    bl u_print
    b 7f
ovl_selftest_fail_stack:
    add sp, sp, #4096
ovl_selftest_fail:
    mov x19, x0
    adr x0, msg_ovl_fail
    bl u_print
    mov x0, x19
    bl u_putdec
    adr x0, msg_ovl_nl
    bl u_print
#endif
    adr x0, msg_aina_ok
    bl u_print
    b 7f
6:
    adr x0, msg_aina_fail
    bl u_print
7:
    // AINA-FS config: read /init.conf via SYS_AINA_OPEN/READ/CLOSE
    // (20/21/23, #53) into a stack buffer (8 KiB file + 16-entry table),
    // log it raw, then parse `service <name>` lines into the table.
    // On QEMU builds (no ainafs.S) open returns -ENODEV and the
    // compiled-in default table is used, exactly as before.
    // Registers: x19 = fd, x20 = buf, x21 = bytes read, then after the
    // parse x21 = table ptr and x22 = table count for the main loop.
    adr x0, path_init_conf
    mov x1, #0                   // O_RDONLY
    mov x8, #20                  // SYS_AINA_OPEN
    svc #0
    cmp x0, #0
    b.lt conf_unavail
    mov x19, x0                  // fd
    adr x0, msg_conf_begin
    bl u_print
    mov x9, #8320
    sub sp, sp, x9                 // 8192-byte file buffer + 128-byte table
    mov x20, sp                  // buf (table at buf+8192)
    mov x21, #0                  // total bytes read
conf_read_loop:
    mov x9, #8191
    sub x9, x9, x21              // remaining capacity
    cmp x9, #0
    b.le conf_read_done          // buffer full: parse what we have
    mov x2, #255
    cmp x9, #255
    csel x2, x9, x2, lo          // chunk = min(255, remaining)
    mov x0, x19
    add x1, x20, x21
    mov x8, #21                  // SYS_AINA_READ
    svc #0
    cmp x0, #0
    b.le conf_read_done          // 0 = EOF, <0 = error: stop either way
    mov x22, x0                  // bytes this chunk (temp until parse)
    mov x0, #1                   // console stdout
    add x1, x20, x21
    mov x2, x22
    mov x8, #1                   // SYS_WRITE
    svc #0
    add x21, x21, x22
    b conf_read_loop
conf_read_done:
    strb wzr, [x20, x21]         // NUL-terminate the file copy
    mov x0, x19
    mov x8, #23                  // SYS_AINA_CLOSE
    svc #0
    adr x0, msg_conf_end
    bl u_print
    b conf_parse
conf_unavail:
    adr x0, msg_conf_unavail
    bl u_print
    adr x21, default_table       // compiled-in fallback table
#ifdef INIT_LOOP_DEFAULT
    mov x22, #1                  // loop variant fallback table is just {sh}
#else
    mov x22, #4
#endif
    b conf_start_svc
conf_parse:
    // Parse lines of form `service <name>`; '#' comments and blank
    // lines are skipped, unknown lines are ignored. Names are
    // NUL-terminated in place. x20 = buf, x21 = len, x23 = table,
    // x22 = count, x10 = cursor. Pure loop: only x9-x16 temps used.
    add x23, x20, #8192          // table base (stack, past the buffer)
    mov x22, #0                  // count
    mov x10, #0                  // cursor
parse_skip_ws:
    cmp x10, x21
    b.hs parse_done
    ldrb w11, [x20, x10]
    cmp w11, #0x20
    b.eq parse_advance
    cmp w11, #0x09
    b.eq parse_advance
    cmp w11, #0x0D
    b.eq parse_advance
    cmp w11, #0x0A
    b.eq parse_advance
    b parse_line_start
parse_advance:
    add x10, x10, #1
    b parse_skip_ws
parse_line_start:
    cmp w11, #0x23               // '#': comment to end of line
    b.eq parse_skip_eol
    b parse_token1
parse_skip_eol:
    cmp x10, x21
    b.hs parse_skip_ws
    ldrb w11, [x20, x10]
    add x10, x10, #1
    cmp w11, #0x0A
    b.ne parse_skip_eol
    b parse_skip_ws
parse_token1:
    mov x12, x10                 // token1 start
parse_tok1_scan:
    cmp x10, x21
    b.hs parse_tok1_end
    ldrb w11, [x20, x10]
    cmp w11, #0x20
    b.eq parse_tok1_end
    cmp w11, #0x09
    b.eq parse_tok1_end
    cmp w11, #0x0D
    b.eq parse_tok1_end
    cmp w11, #0x0A
    b.eq parse_tok1_end
    add x10, x10, #1
    b parse_tok1_scan
parse_tok1_end:
    sub x13, x10, x12            // token1 length
    cmp x13, #7
    b.ne parse_skip_eol
    add x15, x20, x12            // token1 ptr
    adr x16, str_service
    mov x14, #0
parse_tok1_cmp:
    cmp x14, #7
    b.hs parse_skip_inline_ws
    ldrb w11, [x15, x14]
    ldrb w13, [x16, x14]
    cmp w11, w13
    b.ne parse_skip_eol
    add x14, x14, #1
    b parse_tok1_cmp
parse_skip_inline_ws:
    cmp x10, x21
    b.hs parse_done
    ldrb w11, [x20, x10]
    cmp w11, #0x20
    b.eq parse_inline_advance
    cmp w11, #0x09
    b.eq parse_inline_advance
    b parse_token2
parse_inline_advance:
    add x10, x10, #1
    b parse_skip_inline_ws
parse_token2:
    mov x12, x10                 // token2 (service name) start
parse_tok2_scan:
    cmp x10, x21
    b.hs parse_tok2_end
    ldrb w11, [x20, x10]
    cmp w11, #0x20
    b.eq parse_tok2_end
    cmp w11, #0x09
    b.eq parse_tok2_end
    cmp w11, #0x0D
    b.eq parse_tok2_end
    cmp w11, #0x0A
    b.eq parse_tok2_end
    add x10, x10, #1
    b parse_tok2_scan
parse_tok2_end:
    cmp x12, x10
    b.eq parse_skip_eol          // empty name: ignore line
    cmp x22, #16
    b.hs parse_skip_eol          // table full (16): ignore rest
    mov w14, #0
    cmp x10, x21
    b.hs parse_tok2_have_delim
    ldrb w14, [x20, x10]         // delimiter char (0 if at end)
parse_tok2_have_delim:
    strb wzr, [x20, x10]         // NUL-terminate the name in place
    add x15, x20, x12
    str x15, [x23, x22, lsl #3]  // table[count] = name ptr
    add x22, x22, #1
    add x10, x10, #1             // step past the overwritten delimiter
    cmp w14, #0x0A               // was '\n'? next line starts here
    b.eq parse_skip_ws
    cbz w14, parse_skip_ws       // was end-of-buffer
    b parse_skip_eol             // was inline ws: skip rest of line
parse_done:
    cbz x22, conf_fallback       // file read but no service lines
    mov x21, x23                 // table ptr for the main loop
    b conf_have_table
conf_fallback:
    adr x0, msg_conf_empty
    bl u_print
    adr x21, default_table
#ifdef INIT_LOOP_DEFAULT
    mov x22, #1                  // loop variant fallback table is just {sh}
#else
    mov x22, #4
#endif
conf_have_table:
    adr x0, msg_conf_services1   // "INIT: init.conf services="
    bl u_print
    mov x0, x22
    bl u_putdec
    adr x0, msg_crlf
    bl u_print
conf_start_svc:
    // Service table, entry 0 (x26 = 0 at this point).
    ldr x0, [x21, x26, lsl #3]
    bl init_arm_kill
    bl init_spawn_svc
    mov x25, x0
    cmp x25, #0
    b.le init_exec_fail

init_loop:
    // AI supervision (#56): ensure the detached aiinfer daemon is
    // alive -- SYS_AI_START (36) spawns it when none/dead and returns
    // the live pid otherwise. Runs every loop so a crashed model is
    // respawned here while the phone keeps running other services.
    mov x8, #36
    svc #0
    cmp x0, #0
    b.le 1f
    adrp x9, aiinfer_pid
    add x9, x9, :lo12:aiinfer_pid
    ldr x10, [x9]
    cmp x0, x10
    b.eq 1f
    str x0, [x9]
    mov x28, x0
    adr x0, msg_init_aiinfer
    bl u_print
    mov x0, x28
    bl u_putdec
    adr x0, msg_crlf
    bl u_print
1:
    cbz x27, 4f
    // svc-c is up and sleeping: give it a moment, then kill it. Init must
    // restart on kill exactly like on crash (acceptance: "Killing a
    // service restarts it").
    mov x0, #30
    mov x8, #6                   // sleep 30 ms
    svc #0
    adr x0, msg_init_killing1
    bl u_print
    mov x0, x25
    bl u_putdec
    adr x0, msg_init_killing2
    bl u_print
    mov x0, x25
    mov x8, #17                  // SYS_KILL (status 137)
    svc #0
    mov x27, #0
4:
    sub sp, sp, #16
    mov x28, sp                  // &status
    mov x0, #-1                  // any child
    mov x1, x28
    mov x8, #15                  // SYS_WAIT
    svc #0
    mov x24, x0                  // reaped pid (or -errno)
    ldr w23, [x28]               // valid if x24 > 0
    add sp, sp, #16
    cmp x24, #0
    b.le init_wait_err
    cmp x24, x25
    b.ne init_reaped_orphan

    // The supervised service exited (any cause): log and restart.
    add x26, x26, #1
    adr x0, msg_init_svc_exit1   // "INIT: svc pid="
    bl u_print
    mov x0, x24
    bl u_putdec
    adr x0, msg_init_svc_exit2   // " exited status="
    bl u_print
    mov x0, x23
    bl u_putdec
    adr x0, msg_init_restart     // " restart #"
    bl u_print
    mov x0, x26
    bl u_putdec
    adr x0, msg_crlf
    bl u_print

    // Shutdown/reboot IPC (#53): the exited service may have queued a
    // request in PID 1's mailbox before exiting (the EL0 shell does this
    // for reboot/poweroff, then exits so init can act here).
    bl init_poll_ipc

    // Advance to the next table entry (x26 now equals its index), or
    // drain when the table is exhausted.
    cmp x26, x22
    b.hs init_drain
    ldr x0, [x21, x26, lsl #3]
    bl init_arm_kill
    bl init_spawn_svc
    mov x25, x0
    cmp x25, #0
    b.le init_exec_fail
    b init_loop

init_reaped_orphan:
    mov x0, x24
    mov x1, x23
    bl init_print_reaped
    b init_loop

init_wait_err:
    // SYS_WAIT failed (-ECHILD & friends) while the service should be
    // alive: log, pause briefly and retry instead of spinning hot.
    adr x0, msg_init_wait_err
    bl u_print
    mov x0, #100
    mov x8, #6                   // sleep 100 ms
    svc #0
    b init_loop

init_drain:
    // Sequence done: reap any adopted orphans still outstanding, then PASS.
    sub sp, sp, #16
    mov x28, sp
    mov x0, #-1
    mov x1, x28
    mov x8, #15                  // SYS_WAIT
    svc #0
    mov x24, x0
    ldr w23, [x28]
    add sp, sp, #16
    cmp x24, #0
    b.le init_pass               // -ECHILD: no children left
    mov x0, x24
    mov x1, x23
    bl init_print_reaped
    b init_drain

init_pass:
#ifdef INIT_LOOP_DEFAULT
    // Default-boot variant: PID 1 never exits. Orphans are drained above;
    // wrap to the first table entry and keep supervising forever.
    mov x26, #0
    b conf_start_svc
#else
    adr x0, msg_init_pass
    bl u_print
    mov x0, #0
    b u_exit
#endif

init_exec_fail:
    adr x0, msg_init_spawn_fail
    bl u_print
    mov x0, #1
    b u_exit

// init_arm_kill(x0 = service name) — set x27 if the name's last char is
// 'c' (svc-c: the sleeping service init must SYS_KILL, #53 acceptance).
// Preserves x0; clobbers x9-x11 only.
init_arm_kill:
    mov x27, #0
    mov x9, #0
    mov w11, #0
1:
    ldrb w10, [x0, x9]
    cbz w10, 2f
    mov w11, w10
    add x9, x9, #1
    b 1b
2:
    cmp w11, #'c'
    b.ne 3f
    mov x27, #1
3:
    ret

// init_spawn_svc(x0 = argv0) -> x0 = child pid (or negative -errno)
// Exec-by-path first (#53): try /bin/<name> from AINA-FS (a name starting
// with '/' is a literal path) via init_try_fs_load; on any failure fall
// back to the embedded images — name "sh" execs the EL0 shell image
// (user/sh/sh.S via sh_blob.S), every other name the svc image (behaviour
// selected by the name's last char). Locals: x21 = argv0, x22 = source
// flag (0 embedded, 1 FS path; caller x22 restored), x19/x20 = image/len.
init_spawn_svc:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x21, x0                  // argv0
    mov x22, #0                  // source: 0 = embedded, 1 = FS path
    mov x0, x21
    bl init_try_fs_load          // -> x0 = image ptr or 0, x1 = length
    cbz x0, spawn_embedded
    mov x19, x0
    mov x20, x1
    mov x22, #1
    b spawn_exec
spawn_embedded:
    mov x22, #0
    ldrb w9, [x21, #0]
    cmp w9, #'s'
    b.ne spawn_svc
    ldrb w9, [x21, #1]
    cmp w9, #'h'
    b.ne spawn_svc
    ldrb w9, [x21, #2]
    cbnz w9, spawn_svc
    adr x19, sh_image_start
    adr x20, sh_image_end
    sub x20, x20, x19            // image length
    b spawn_exec
spawn_svc:
    adr x19, svc_image_start
    adr x20, svc_image_end
    sub x20, x20, x19            // image length
spawn_exec:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x8, #16                  // SYS_EXEC
    svc #0
    mov x19, x0                  // child pid or -errno
    cmp x19, #0
    b.ge spawn_ok
    cmp x22, #1
    b.ne spawn_failed
    // The FS image was rejected (bad format/CRC/...): log and retry once
    // with the embedded image instead of taking PID 1 down with it.
    adr x0, msg_fs_exec_fail1    // "INIT: exec "
    bl u_print
    mov x0, x21
    bl u_print
    adr x0, msg_fs_exec_fail2    // " failed (using embedded image)\r\n"
    bl u_print
    b spawn_embedded
spawn_failed:
    adr x0, msg_init_spawn_fail
    bl u_print
    b spawn_ret
spawn_ok:
    adr x0, msg_init_spawn       // "INIT: spawned svc pid="
    bl u_print
    mov x0, x19
    bl u_putdec
    adr x0, msg_crlf
    bl u_print
spawn_ret:
    mov x0, x19
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// init_try_fs_load(x0 = service name) -> x0 = image ptr in exec_img_buf
// (or 0 when no usable FS image), x1 = image length. Builds the path
// (/bin/<name>, or the name verbatim when it starts with '/'), opens it
// O_RDONLY and reads it into the 64 KiB exec buffer; SYS_EXEC copies the
// image synchronously, so the buffer can be reused for the next spawn.
// Absent/unreadable files fail silently (the QEMU/no-FS and embedded-only
// cases stay quiet); read errors and oversize are logged. Preserves
// x21-x28; locals x19 = name, x20 = path buffer; stack [sp] = fd,
// [sp+8] = total bytes, [sp+24] = oversize probe byte.
init_try_fs_load:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    sub sp, sp, #48
    mov x19, x0                  // service name
    adr x20, exec_path_buf
    mov x10, #0                  // destination index
    ldrb w9, [x19, #0]
    cmp w9, #'/'
    b.eq load_copy_name          // absolute path: use the name verbatim
    adr x11, path_bin_prefix     // relative name: prefix "/bin/"
    mov x9, #0
load_prefix_loop:
    cmp x9, #5
    b.hs load_copy_name
    ldrb w12, [x11, x9]
    strb w12, [x20, x10]
    add x9, x9, #1
    add x10, x10, #1
    b load_prefix_loop
load_copy_name:
    mov x9, #0
load_name_loop:
    cmp x10, #255                // kernel path copy cap is 256 incl. NUL
    b.hs load_fail
    ldrb w12, [x19, x9]
    cbz w12, load_path_done
    strb w12, [x20, x10]
    add x9, x9, #1
    add x10, x10, #1
    b load_name_loop
load_path_done:
    strb wzr, [x20, x10]
    mov x0, x20
    mov x1, #0                   // O_RDONLY
    mov x8, #20                  // SYS_AINA_OPEN
    svc #0
    cmp x0, #0
    b.lt load_fail               // absent / no FS: silent embedded fallback
    str x0, [sp]                 // fd
    str xzr, [sp, #8]            // total = 0
    adr x0, msg_fs_loading1      // "INIT: loading "
    bl u_print
    mov x0, x20
    bl u_print
    adr x0, msg_fs_loading2      // " from AINA-FS\r\n"
    bl u_print
load_read_loop:
    ldr x10, [sp, #8]            // total
    cmp x10, #65536
    b.hs load_full_check         // buffer full: probe for one more byte
    mov x9, #65536
    sub x9, x9, x10              // remaining capacity
    mov x2, #4096
    cmp x9, x2
    csel x2, x9, x2, lo          // chunk = min(4096, remaining)
    adr x11, exec_img_buf
    add x1, x11, x10             // dst = buf + total
    ldr x0, [sp]                 // fd
    mov x8, #21                  // SYS_AINA_READ
    svc #0
    cmp x0, #0
    b.lt load_read_fail
    cbz x0, load_done            // 0 = EOF
    ldr x10, [sp, #8]
    add x10, x10, x0
    str x10, [sp, #8]
    b load_read_loop
load_full_check:
    ldr x0, [sp]
    add x1, sp, #24              // probe byte
    mov x2, #1
    mov x8, #21                  // SYS_AINA_READ
    svc #0
    cmp x0, #0
    b.gt load_too_large          // more data than the buffer holds
    b.eq load_done               // exactly buffer-sized image
    b load_read_fail
load_done:
    ldr x10, [sp, #8]
    cbz x10, load_fail_close     // empty file: embedded fallback
    ldr x0, [sp]
    mov x8, #23                  // SYS_AINA_CLOSE
    svc #0
    adr x0, exec_img_buf
    ldr x1, [sp, #8]             // length = total bytes read
    b load_ret
load_too_large:
    adr x0, msg_fs_too_big1      // "INIT: "
    bl u_print
    mov x0, x20
    bl u_print
    adr x0, msg_fs_too_big2      // " too large for exec buffer (using embedded image)\r\n"
    bl u_print
    b load_fail_close
load_read_fail:
    adr x0, msg_fs_read_fail1    // "INIT: reading "
    bl u_print
    mov x0, x20
    bl u_print
    adr x0, msg_fs_read_fail2    // " failed (using embedded image)\r\n"
    bl u_print
load_fail_close:
    ldr x9, [sp]
    cmp x9, #0
    b.lt load_fail
    mov x0, x9
    mov x8, #23                  // SYS_AINA_CLOSE
    svc #0
load_fail:
    mov x0, #0
    mov x1, #0
load_ret:
    add sp, sp, #48
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// init_print_reaped(x0 = pid, x1 = status) — "INIT: reaped orphan pid=N status=M"
init_print_reaped:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    adr x0, msg_init_orphan1
    bl u_print
    mov x0, x19
    bl u_putdec
    adr x0, msg_init_orphan2
    bl u_print
    mov x0, x20
    bl u_putdec
    adr x0, msg_crlf
    bl u_print
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// init_poll_ipc — non-blocking mailbox check between services (#53).
// One message is consumed per reap boundary. Recognised payloads are the
// exact magics the EL0 shell sends: "AINA_REBOOT" (11 bytes) and
// "AINA_POWEROFF" (13 bytes). Anything else (or an empty mailbox, the
// normal case) is ignored and supervision continues. A recognised request
// is acted on via the PID-1-only SYS_REBOOT (27) / SYS_POWEROFF (28); on
// success the call never returns, on firmware refusal (-EIO) init logs
// the failure and keeps supervising. Preserves x21-x28 (x19/x20 locals,
// stack scratch: src pid at [sp], message buffer at [sp+16]).
init_poll_ipc:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    sub sp, sp, #48              // [sp] src pid, [sp+16] msg buffer (32 B)
    mov x0, sp                   // out_src_pid
    add x1, sp, #16              // buf
    mov x2, #32                  // maxlen
    mov x3, #1                   // nonblock
    mov x8, #13                  // SYS_IPC_RECV
    svc #0
    cmp x0, #0
    b.le ipc_ret                 // <= 0: empty (-EAGAIN) or error — ignore
    mov x19, x0                  // message length
    ldr w20, [sp]                // sender pid
    mov x9, #11
    cmp x19, x9
    b.ne ipc_try_poweroff
    adr x10, msg_ipc_reboot_magic
    add x11, sp, #16
    mov x9, #0
ipc_reboot_cmp:
    cmp x9, #11
    b.hs ipc_do_reboot
    ldrb w12, [x11, x9]
    ldrb w13, [x10, x9]
    cmp w12, w13
    b.ne ipc_ret                 // unknown payload: ignore
    add x9, x9, #1
    b ipc_reboot_cmp
ipc_try_poweroff:
    mov x9, #13
    cmp x19, x9
    b.ne ipc_ret
    adr x10, msg_ipc_poweroff_magic
    add x11, sp, #16
    mov x9, #0
ipc_poweroff_cmp:
    cmp x9, #13
    b.hs ipc_do_poweroff
    ldrb w12, [x11, x9]
    ldrb w13, [x10, x9]
    cmp w12, w13
    b.ne ipc_ret                 // unknown payload: ignore
    add x9, x9, #1
    b ipc_poweroff_cmp
ipc_do_reboot:
    adr x0, msg_ipc_reboot1      // "INIT: reboot requested by pid="
    bl u_print
    mov x0, x20
    bl u_putdec
    adr x0, msg_crlf
    bl u_print
    mov x8, #27                  // SYS_REBOOT (PID 1 only, PSCI SYSTEM_RESET)
    svc #0
    // Returned: firmware refused — log and keep supervising.
    adr x0, msg_ipc_reboot_fail
    bl u_print
    b ipc_ret
ipc_do_poweroff:
    adr x0, msg_ipc_poweroff1    // "INIT: poweroff requested by pid="
    bl u_print
    mov x0, x20
    bl u_putdec
    adr x0, msg_crlf
    bl u_print
    mov x8, #28                  // SYS_POWEROFF (PID 1 only, PSCI SYSTEM_OFF)
    svc #0
    adr x0, msg_ipc_poweroff_fail
    bl u_print
ipc_ret:
    add sp, sp, #48
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// u_exit(x0 = status)
u_exit:
    mov x8, #0
    svc #0
    b .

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
    mov x8, #1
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
msg_init_warn:
    .asciz "INIT: WARN getpid != 1, supervising anyway\r\n"
msg_init_online:
    .asciz "INIT: pid 1 online\r\n"
msg_init_aiinfer:
    .asciz "INIT: aiinfer pid="
msg_init_aiinfer_fail:
    .asciz "INIT: aiinfer spawn failed\r\n"
msg_init_aiinfer_re:
    .asciz "INIT: aiinfer restarted pid="
msg_mount_ok:
    .asciz "INIT: mount ok\r\n"
msg_mount_deferred:
    .asciz "INIT: mount deferred (ENODEV: AINA-FS syscall surface pending)\r\n"
msg_aina_ok:
    .asciz "INIT: AINA-FS mounted (cache partition)\r\n"
msg_aina_fail:
    .asciz "INIT: AINA-FS mount failed\r\n"
msg_conf_begin:
    .asciz "INIT: /init.conf:\r\n"
msg_conf_end:
    .asciz "INIT: /init.conf done\r\n"
msg_conf_unavail:
    .asciz "INIT: /init.conf unavailable (using compiled-in services)\r\n"
msg_conf_empty:
    .asciz "INIT: /init.conf has no services (using compiled-in)\r\n"
msg_conf_services1:
    .asciz "INIT: init.conf services="
str_service:
    .asciz "service"
path_init_conf:
    .asciz "/init.conf"
path_root:
    .asciz "/"
path_ovl_new:
    .asciz "/nested/new.txt"
path_ovl_old:
    .asciz "/nested/lower.txt"
path_ovl_moved:
    .asciz "/nested/moved.txt"
path_ovl_empty:
    .asciz "/empty-dir"
path_ovl_nested:
    .asciz "/nested"
msg_ovl_pass:
    .asciz "INIT: overlay runtime PASS\r\n"
msg_ovl_fail:
    .asciz "INIT: overlay runtime FAIL rc="
msg_ovl_mount_rc:
    .asciz "INIT: overlay mount rc="
msg_ovl_nl:
    .asciz "\r\n"
msg_ovl_step_mount:
    .asciz "INIT: overlay mounted\r\n"
msg_ovl_step_create:
    .asciz "INIT: overlay create ok\r\n"
msg_ovl_step_rename:
    .asciz "INIT: overlay rename ok\r\n"
msg_ovl_step_rmdir:
    .asciz "INIT: overlay rmdir ok\r\n"
msg_init_spawn:
    .asciz "INIT: spawned svc pid="
msg_init_spawn_fail:
    .asciz "INIT: svc exec FAILED\r\n"
msg_init_svc_exit1:
    .asciz "INIT: svc pid="
msg_init_svc_exit2:
    .asciz " exited status="
msg_init_restart:
    .asciz " restart #"
msg_init_killing1:
    .asciz "INIT: sending kill to svc pid="
msg_init_killing2:
    .asciz "\r\n"
msg_init_orphan1:
    .asciz "INIT: reaped orphan pid="
msg_init_orphan2:
    .asciz " status="
msg_init_wait_err:
    .asciz "INIT: wait failed, retrying\r\n"
msg_init_pass:
    .asciz "INIT: PASS supervision complete\r\n"
msg_ipc_reboot_magic:
    .asciz "AINA_REBOOT"
msg_ipc_poweroff_magic:
    .asciz "AINA_POWEROFF"
msg_ipc_reboot1:
    .asciz "INIT: reboot requested by pid="
msg_ipc_poweroff1:
    .asciz "INIT: poweroff requested by pid="
msg_ipc_reboot_fail:
    .asciz "INIT: SYS_REBOOT failed (continuing supervision)\r\n"
msg_ipc_poweroff_fail:
    .asciz "INIT: SYS_POWEROFF failed (continuing supervision)\r\n"
msg_fs_loading1:
    .asciz "INIT: loading "
msg_fs_loading2:
    .asciz " from AINA-FS\r\n"
msg_fs_read_fail1:
    .asciz "INIT: reading "
msg_fs_read_fail2:
    .asciz " failed (using embedded image)\r\n"
msg_fs_too_big1:
    .asciz "INIT: "
msg_fs_too_big2:
    .asciz " too large for exec buffer (using embedded image)\r\n"
msg_fs_exec_fail1:
    .asciz "INIT: exec "
msg_fs_exec_fail2:
    .asciz " failed (using embedded image)\r\n"
path_bin_prefix:
    .asciz "/bin/"
msg_crlf:
    .asciz "\r\n"
argv0_svc_a:
    .asciz "svc-a"
argv0_svc_b:
    .asciz "svc-b"
argv0_svc_c:
    .asciz "svc-c"
argv0_svc_d:
    .asciz "svc-d"
argv0_sh:
    .asciz "sh"
#ifdef INIT_LOOP_DEFAULT
default_table:
    .quad argv0_sh
#else
default_table:
    .quad argv0_svc_a
    .quad argv0_svc_b
    .quad argv0_svc_c
    .quad argv0_svc_d
#endif

.section .bss
.balign 8
// Exec-by-path staging buffers (#53): the image SYS_EXEC copies from and
// the /bin/<name> path built per spawn. Zeroed by the flat loader.
exec_img_buf:
    .skip 65536
exec_path_buf:
    .skip 320
aiinfer_pid:
    .skip 8                      // supervised AI daemon pid (#56, 0 = none)

#endif
