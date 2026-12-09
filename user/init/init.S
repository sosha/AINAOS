// user/init/init.S — init as PID 1: startup and service supervision (#53).
//
// The first user process (EL0; see docs/hardware/init.md). On entry it:
//
//   1. probes the AINA-FS mount syscall (18) — reserved number, currently
//      -ENODEV until the FS syscall surface lands with the AINA-FS slice;
//   2. mounts AINA-FS via SYS_AINA_MOUNT (19) from the "cache" partition,
//      then reads /init.conf via SYS_AINA_OPEN/READ/CLOSE (20/21/23) and
//      logs its contents (or that it is unavailable, e.g. QEMU -ENODEV);
//   3. spawns the svc service (embedded flat image, SYS_EXEC 16), which
//      init supervises for the whole boot: whenever the service exits —
//      cleanly, by fault (139) or by kill (137) — init reaps it via
//      SYS_WAIT (15), logs the status and restarts it;
//   4. reaps orphaned grandchildren adopted by PID 1 (kernel reparenting,
//      sched.S task_exit): svc spawns gc and exits, gc's ppid becomes 1,
//      and init's wait(-1) collects it — orphans never accumulate.
//
// The service table is compiled in for now (svc-a..d in the acceptance
// image). A file-based config (/init.conf on AINA-FS) replaces it once the
// FS syscall surface exists; the supervision logic is unchanged. A future
// EL0 shell (user/sh) becomes just another supervised service, and the
// default boot switches from the kernel shell ([P6-03] second slice) to
// this init once user/sh exists. Shutdown/reboot requests from services
// arrive over IPC in that slice; the kernel half is SYS_KILL/SYS_WAIT here.
//
// Supervisor state lives in helper-safe registers across syscalls (the
// kernel preserves x21-x28; u_print/u_putdec only touch x19/x20):
//   x25 = current service pid, x26 = restart count, x27 = kill-armed flag,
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
    adr x0, msg_aina_ok
    bl u_print
    b 7f
6:
    adr x0, msg_aina_fail
    bl u_print
7:
    // AINA-FS config: try to read /init.conf via SYS_AINA_OPEN/READ/CLOSE
    // (20/21/23, #53). On QEMU builds (no ainafs.S) open returns -ENODEV.
    // Content is logged raw; supervision below runs from the compiled-in
    // service table either way until the file-based table lands.
    adr x0, path_init_conf
    mov x1, #0                   // O_RDONLY
    mov x8, #20                  // SYS_AINA_OPEN
    svc #0
    cmp x0, #0
    b.lt conf_unavail
    mov x19, x0                  // fd
    adr x0, msg_conf_begin
    bl u_print
    sub sp, sp, #256
    mov x20, sp                  // read buffer
conf_read_loop:
    mov x0, x19
    mov x1, x20
    mov x2, #255
    mov x8, #21                  // SYS_AINA_READ
    svc #0
    cmp x0, #0
    b.le conf_read_done          // 0 = EOF, <0 = error: stop either way
    mov x21, x0                  // bytes read
    mov x0, #1                   // console stdout
    mov x1, x20
    mov x2, x21
    mov x8, #1                   // SYS_WRITE
    svc #0
    b conf_read_loop
conf_read_done:
    mov x0, x19
    mov x8, #23                  // SYS_AINA_CLOSE
    svc #0
    add sp, sp, #256
    adr x0, msg_conf_end
    bl u_print
    b conf_start_svc
conf_unavail:
    adr x0, msg_conf_unavail
    bl u_print
conf_start_svc:
    // Service table, entry 1: svc-a.
    adr x0, argv0_svc_a
    bl init_spawn_svc
    mov x25, x0
    cmp x25, #0
    b.le init_exec_fail

init_loop:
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

    cmp x26, #1
    b.eq init_spawn_b
    cmp x26, #2
    b.eq init_spawn_c
    cmp x26, #3
    b.eq init_spawn_d
    b init_drain                 // 4th exit: sequence complete

init_spawn_b:
    adr x0, argv0_svc_b
    bl init_spawn_svc
    mov x25, x0
    cmp x25, #0
    b.le init_exec_fail
    b init_loop

init_spawn_c:
    adr x0, argv0_svc_c
    bl init_spawn_svc
    mov x25, x0
    cmp x25, #0
    b.le init_exec_fail
    mov x27, #1                  // arm the kill test for this incarnation
    b init_loop

init_spawn_d:
    adr x0, argv0_svc_d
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
    adr x0, msg_init_pass
    bl u_print
    mov x0, #0
    b u_exit

init_exec_fail:
    adr x0, msg_init_spawn_fail
    bl u_print
    mov x0, #1
    b u_exit

// init_spawn_svc(x0 = argv0) -> x0 = child pid (or negative -errno)
init_spawn_svc:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov x21, x0                  // argv0
    adr x19, svc_image_start
    adr x20, svc_image_end
    sub x20, x20, x19            // image length
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x8, #16                  // SYS_EXEC
    svc #0
    mov x19, x0                  // child pid or -errno
    cmp x19, #0
    b.lt 1f
    adr x0, msg_init_spawn       // "INIT: spawned svc pid="
    bl u_print
    mov x0, x19
    bl u_putdec
    adr x0, msg_crlf
    bl u_print
    b 2f
1:
    adr x0, msg_init_spawn_fail
    bl u_print
2:
    mov x0, x19
    ldp x21, xzr, [sp], #16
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
path_init_conf:
    .asciz "/init.conf"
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

#endif
