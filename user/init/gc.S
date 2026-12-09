// user/init/gc.S — grandchild process for the init-supervision test (#53).
//
// Spawned by the svc service (SYS_EXEC) right before svc exits, so by the
// time this program finishes its parent is dead and it has been adopted by
// PID 1 (kernel orphan adoption, sched.S task_exit #53). It sleeps briefly
// to guarantee the ordering svc-exit -> adoption -> gc-exit -> init reaps
// the orphan, proving init's wait(-1) drains adopted children.

#ifdef GC_USER_BUILD

.section .text
.align 4
.global _start
_start:
    adr x0, msg_gc_start
    bl u_print
    mov x8, #7                   // getpid
    svc #0
    bl u_putdec
    adr x0, msg_gc_mid
    bl u_print

    mov x0, #50                  // sleep 50 ms (parent exits meanwhile)
    mov x8, #6
    svc #0

    adr x0, msg_gc_done
    bl u_print
    mov x0, #0
    b u_exit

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
msg_gc_start:
    .asciz "GC: start pid="
msg_gc_mid:
    .asciz " (orphan-to-be)\r\n"
msg_gc_done:
    .asciz "GC: done\r\n"

#endif
