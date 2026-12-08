// user/el0test.S — the embedded EL0 acceptance program for issue #51.
//
// Built into the kernel image only with -DEL0_SELFTEST. It is position
// independent (PC-relative addressing only), so the kernel can copy these bytes
// verbatim into a task's user slab and execute them at USER_VA_BASE.
//
// The program exercises:
//   - write() and getpid()/time() syscalls,
//   - EFAULT on a kernel pointer and on an address past the user window,
//   - yield() and sleep() round trips,
//   - a direct EL0 load from kernel memory, which must kill the task instead of
//     panicking the kernel.

#ifdef EL0_SELFTEST

.section .text.user, "ax"
.align 4

.global user_program_start
user_program_start:
    // hello from EL0 through write(1, buf, len)
    mov x0, #1
    adr x1, msg_hello
    mov x2, #(msg_hello_end - msg_hello)
    bl u_write

    // getpid() must return a non-zero task id
    mov x8, #7
    svc #0
    cbz x0, u_fail

    // time() must be monotonic
    mov x8, #8
    svc #0
    mov x19, x0
    mov x8, #8
    svc #0
    cmp x0, x19
    b.lo u_fail

    // write() with a kernel pointer must return -EFAULT (-14)
    mov x0, #1
    movz x1, #0x4008, lsl #16        // 0x40080000: kernel image
    mov x2, #4
    bl u_write
    cmn x0, #14
    b.ne u_fail

    // write() with a pointer one byte past the user window must also EFAULT
    mov x0, #1
    movz x1, #0x40, lsl #32          // 0x4000000000
    movk x1, #0x20, lsl #16          // + 0x200000 (end of slab)
    mov x2, #4
    bl u_write
    cmn x0, #14
    b.ne u_fail

    mov x0, #1
    adr x1, msg_efault
    mov x2, #(msg_efault_end - msg_efault)
    bl u_write

    // yield() must return to this task
    mov x8, #2
    svc #0
    mov x0, #1
    adr x1, msg_yield
    mov x2, #(msg_yield_end - msg_yield)
    bl u_write

    // sleep() needs the timer IRQ and the idle loop to schedule us again
    mov x0, #20
    mov x8, #6
    svc #0
    mov x0, #1
    adr x1, msg_sleep
    mov x2, #(msg_sleep_end - msg_sleep)
    bl u_write

    // Announce the isolation probe, then read a kernel address from EL0.
    mov x0, #1
    adr x1, msg_probe
    mov x2, #(msg_probe_end - msg_probe)
    bl u_write

    movz x19, #0x4008, lsl #16       // 0x40080000
    ldr w0, [x19]                    // must raise a lower-EL data abort
    // If execution continues, EL0 could read kernel memory: report failure.
    mov x0, #1
    adr x1, msg_readable
    mov x2, #(msg_readable_end - msg_readable)
    bl u_write
    b u_fail

u_fail:
    mov x0, #1
    adr x1, msg_fail
    mov x2, #(msg_fail_end - msg_fail)
    bl u_write
    mov x0, #1
u_exit:
    mov x8, #0
    svc #0
    b .

// u_write(x0=fd, x1=buf, x2=len) -> x0 = bytes written
u_write:
    mov x8, #1
    svc #0
    ret

msg_hello:
    .ascii "EL0-USER: hello from EL0\r\n"
msg_hello_end:
msg_efault:
    .ascii "EL0-USER: EFAULT ok\r\n"
msg_efault_end:
msg_yield:
    .ascii "EL0-USER: yield ok\r\n"
msg_yield_end:
msg_sleep:
    .ascii "EL0-USER: sleep ok\r\n"
msg_sleep_end:
msg_probe:
    .ascii "EL0-USER: probing kernel VA 0x40080000\r\n"
msg_probe_end:
msg_readable:
    .ascii "EL0-USER: FAIL (kernel memory readable)\r\n"
msg_readable_end:
msg_fail:
    .ascii "EL0-USER: FAIL\r\n"
msg_fail_end:

.global user_program_end
user_program_end:

#endif
