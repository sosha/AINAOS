// user/init/svc.S — supervised service for the #53 init acceptance test.
//
// One binary, four behaviours selected by the last character of argv[0]
// (init passes "svc-a" .. "svc-d" via SYS_EXEC):
//
//   a: spawn gc.S grandchild, exit(3)     -> init restarts (#1), gc orphaned
//   b: fault on a kernel address          -> kernel kills us (status 139),
//                                            init restarts (#2) [crash restart]
//   c: spawn gc, sleep 5 s                -> init SIGKILLs us (status 137),
//                                            init restarts (#3) [kill restart]
//   d: FS write probe, then exit(0)        -> init drains orphans, PASS
//      (opens/creates+truncates /fs-write-test.txt via SYS_AINA_* 20-23,
//      writes a marker, reads it back and compares; where no AINA-FS is
//      linked the open fails -ENODEV and mode d stays a plain exit(0))
//
// The embedded gc image comes from svc_blob.S (.incbin build/gc.aina).

#ifdef SVC_USER_BUILD

.section .text
.align 4
.global _start
_start:
    mov x19, sp
    ldr x21, [x19, #8]           // argv[0]

    adr x0, msg_svc_start
    bl u_print
    mov x0, x21
    bl u_print
    adr x0, msg_pid_eq
    bl u_print
    mov x8, #7                   // getpid
    svc #0
    bl u_putdec
    adr x0, msg_crlf
    bl u_print

    // Behaviour = last char of argv[0].
    mov x0, x21
    bl u_strlen
    cbz x0, svc_exit0
    sub x10, x0, #1
    ldrb w9, [x21, x10]
    cmp w9, #'a'
    b.eq svc_mode_a
    cmp w9, #'b'
    b.eq svc_mode_b
    cmp w9, #'c'
    b.eq svc_mode_c
    cmp w9, #'d'
    b.eq svc_mode_d
    b svc_exit0                  // unknown: clean exit

svc_mode_a:
    bl svc_spawn_gc
    adr x0, msg_svc_a_done
    bl u_print
    mov x0, #3
    b u_exit

svc_mode_b:
    adr x0, msg_svc_b_crash
    bl u_print
    movz x19, #0x4008, lsl #16   // 0x40080000: kernel image
    ldr w0, [x19]                // EL0 data abort -> kernel kills (139)
    b svc_exit0                  // unreachable if EL0 isolation holds

svc_mode_c:
    bl svc_spawn_gc
    adr x0, msg_svc_c_sleep
    bl u_print
    movz x0, #0x1388             // 5000 ms: long enough for init's kill
    mov x8, #6                   // sleep
    svc #0
    b svc_exit0                  // only if init failed to kill us

// Mode d (#53): exercise SYS_AINA_OPEN/CREATE/TRUNC + WRITE + READ +
// CLOSE end-to-end, then exit(0) exactly like the plain mode-d service.
// Any failure still exits 0 (init's sequence is unchanged); the test
// harness greps for the ok/FAILED line. x22 = fd, x23 = buf, x24 = len.
svc_mode_d:
    adr x0, path_fs_test
    mov x1, #0x242               // O_RDWR(2) | O_CREAT(0x40) | O_TRUNC(0x200)
    mov x8, #20                  // SYS_AINA_OPEN
    svc #0
    cmp x0, #0
    b.lt svc_exit0               // no AINA-FS here: plain clean exit
    mov x22, x0                  // fd
    sub sp, sp, #64
    mov x23, sp                  // bounce/compare buffer
    adr x0, data_fs_payload
    bl u_strlen
    mov x24, x0                  // payload length
    mov x0, x22
    adr x1, data_fs_payload
    mov x2, x24
    mov x8, #22                  // SYS_AINA_WRITE
    svc #0
    cmp x0, x24
    b.ne svc_fs_fail
    mov x0, x22
    mov x8, #23                  // SYS_AINA_CLOSE
    svc #0
    adr x0, path_fs_test
    mov x1, #0                   // O_RDONLY
    mov x8, #20                  // SYS_AINA_OPEN (reopen)
    svc #0
    cmp x0, #0
    b.lt svc_fs_fail
    mov x22, x0
    mov x10, #0
svc_fs_zero:
    cmp x10, #64
    b.hs svc_fs_read
    strb wzr, [x23, x10]
    add x10, x10, #1
    b svc_fs_zero
svc_fs_read:
    mov x0, x22
    mov x1, x23
    mov x2, #63
    mov x8, #21                  // SYS_AINA_READ
    svc #0
    cmp x0, x24
    b.ne svc_fs_fail
    mov x10, #0                  // compare buffer vs payload byte-wise
svc_fs_cmp:
    cmp x10, x24
    b.hs svc_fs_ok
    ldrb w11, [x23, x10]
    adr x12, data_fs_payload
    ldrb w12, [x12, x10]
    cmp w11, w12
    b.ne svc_fs_fail
    add x10, x10, #1
    b svc_fs_cmp
svc_fs_ok:
    adr x0, msg_svc_fs_ok
    bl u_print
    mov x0, x22
    mov x8, #23                  // SYS_AINA_CLOSE
    svc #0
    add sp, sp, #64
    b svc_exit0
svc_fs_fail:
    adr x0, msg_svc_fs_fail
    bl u_print
    mov x0, x22
    mov x8, #23                  // SYS_AINA_CLOSE (best effort)
    svc #0
    add sp, sp, #64
    b svc_exit0

svc_exit0:
    mov x0, #0
u_exit:
    mov x8, #0
    svc #0
    b .

// svc_spawn_gc() — SYS_EXEC the embedded grandchild, print its pid.
svc_spawn_gc:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    adr x19, gc_image_start
    adr x20, gc_image_end
    sub x20, x20, x19            // image length
    mov x0, x19
    mov x1, x20
    adr x2, argv0_gc
    mov x8, #16                  // SYS_EXEC (#53)
    svc #0
    mov x19, x0                  // gc pid (or -errno)
    adr x0, msg_svc_gc_pid
    bl u_print
    cmp x19, #0
    b.lt 1f
    mov x0, x19
    bl u_putdec
    b 2f
1:
    adr x0, msg_svc_gc_fail
    bl u_print
2:
    adr x0, msg_crlf
    bl u_print
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// u_strlen(x0 = string) -> x0 = length
u_strlen:
    mov x1, #0
1:
    ldrb w2, [x0, x1]
    cbz w2, 2f
    add x1, x1, #1
    b 1b
2:
    mov x0, x1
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
msg_svc_start:
    .asciz "SVC: start argv0="
msg_pid_eq:
    .asciz " pid="
msg_crlf:
    .asciz "\r\n"
msg_svc_gc_pid:
    .asciz "SVC: spawned gc pid="
msg_svc_gc_fail:
    .asciz "SVC: gc exec FAILED"
msg_svc_a_done:
    .asciz "SVC: mode a done, exiting 3\r\n"
msg_svc_b_crash:
    .asciz "SVC: mode b crashing now\r\n"
msg_svc_c_sleep:
    .asciz "SVC: mode c sleeping, awaiting kill\r\n"
msg_svc_fs_ok:
    .asciz "SVC: fs write+readback ok\r\n"
msg_svc_fs_fail:
    .asciz "SVC: fs write FAILED\r\n"
path_fs_test:
    .asciz "/fs-write-test.txt"
data_fs_payload:
    .asciz "AINA-WRITE-MARKER\n"
argv0_gc:
    .asciz "gc"

#endif
