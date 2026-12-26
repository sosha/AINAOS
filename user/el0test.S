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
//   - fb_info()/fb_flush() syscalls: draw a rect into the mapped
//     framebuffer from EL0 and read it back (#56 EL0 draw path),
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

    // SYS_MMAP reserves two anonymous pages without mapping either one.
    movz x0, #0x4000, lsl #16
    movk x0, #0x0040, lsl #32       // USER_MMAP_BASE = 0x4040000000
    mov x1, #1                      // anonymous mapping
    mov x2, #0                      // no file descriptor
    mov x3, #0x2000                 // two pages
    mov x8, #37                     // SYS_MMAP
    svc #0
    movz x19, #0x4000, lsl #16
    movk x19, #0x0040, lsl #32
    cmp x0, x19
    b.ne u_mmap_fail
    movz w9, #0x51A5
    str w9, [x19]                   // first lazy page-in
    ldr w11, [x19]
    movz w12, #0x51A5
    cmp w11, w12
    b.ne u_first_touch_fail
    add x20, x19, #0x1000
    movz w10, #0xA17E
    str w10, [x20]                  // second lazy page-in
    ldr w11, [x19]
    movz w12, #0x51A5
    cmp w11, w12
    b.ne u_pre_evict1_fail
    ldr w11, [x20]
    movz w12, #0xA17E
    cmp w11, w12
    b.ne u_pre_evict2_fail
    mov x0, #1
    adr x1, msg_mmap_faulted
    mov x2, #(msg_mmap_faulted_end - msg_mmap_faulted)
    bl u_write
    mov x0, x19                     // force page 1 through swap-out
    mov x8, #63                     // EL0_SELFTEST-only eviction syscall
    svc #0
    cbnz x0, u_evict_fail
    ldr w11, [x19]
    movz w12, #0x51A5
    cmp w11, w12
    b.ne u_swapin1_fail
    ldr w11, [x20]
    movz w12, #0xA17E
    cmp w11, w12
    b.ne u_swapin2_fail
    mov x0, #1
    adr x1, msg_mmap
    mov x2, #(msg_mmap_end - msg_mmap)
    bl u_write

    // fb_info(): map the framebuffer into our user window, draw a
    // 40x20 brand-orange rect at (100,100) by direct pixel writes,
    // fb_flush(), then read the centre pixel back (#56 EL0 draw path).
    adr x26, fbinfo_buf                // static buffer (stack unused here)
    mov x0, x26
    mov x8, #9
    svc #0
    cbnz x0, u_fail
    ldr x19, [x26]                     // mapped FB user VA
    cbz x19, u_fail
    ldr w20, [x26, #8]                 // width
    cmp w20, #140
    b.lo u_fail
    ldr w21, [x26, #16]                // stride (bytes)
    ldr w22, [x26, #12]                // height
    cmp w22, #120
    b.lo u_fail
    movz w23, #0x6AFF
    movk w23, #0xFF2B, lsl #16         // COL_ORANGE word 0xFF2B6AFF
    mov x24, #100                      // y
fb_y:
    mov x25, #100                      // x
fb_x:
    mul x0, x24, x21
    add x0, x0, x25, lsl #2
    add x0, x0, x19
    str w23, [x0]
    add x25, x25, #1
    cmp x25, #140
    b.lo fb_x
    add x24, x24, #1
    cmp x24, #120
    b.lo fb_y
    mov x8, #10                        // fb_flush()
    svc #0
    cbnz x0, u_fail
    mov x0, #110                       // centre pixel (120,110)
    mul x0, x0, x21
    add x0, x0, #480
    add x0, x0, x19
    ldr w0, [x0]
    cmp w0, w23
    b.ne u_fail
    mov x0, #1
    adr x1, msg_fb
    mov x2, #(msg_fb_end - msg_fb)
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

u_mmap_fail:
    mov x0, #1
    adr x1, msg_mmap_fail
    mov x2, #(msg_mmap_fail_end - msg_mmap_fail)
    bl u_write
    b u_fail
u_pre_evict1_fail:
    mov x0, #1
    adr x1, msg_pre_evict1_fail
    mov x2, #(msg_pre_evict1_fail_end - msg_pre_evict1_fail)
    bl u_write
    b u_fail
u_first_touch_fail:
    mov x0, #1
    adr x1, msg_first_touch_fail
    mov x2, #(msg_first_touch_fail_end - msg_first_touch_fail)
    bl u_write
    b u_fail
u_pre_evict2_fail:
    mov x0, #1
    adr x1, msg_pre_evict2_fail
    mov x2, #(msg_pre_evict2_fail_end - msg_pre_evict2_fail)
    bl u_write
    b u_fail
u_evict_fail:
    mov x0, #1
    adr x1, msg_evict_fail
    mov x2, #(msg_evict_fail_end - msg_evict_fail)
    bl u_write
    b u_fail
u_swapin1_fail:
    mov x0, #1
    adr x1, msg_swapin1_fail
    mov x2, #(msg_swapin1_fail_end - msg_swapin1_fail)
    bl u_write
    b u_fail
u_swapin2_fail:
    mov x0, #1
    adr x1, msg_swapin2_fail
    mov x2, #(msg_swapin2_fail_end - msg_swapin2_fail)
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
msg_mmap:
    .ascii "EL0-USER: swap eviction+in ok\r\n"
msg_mmap_end:
msg_mmap_faulted:
    .ascii "EL0-USER: mmap pages touched\r\n"
msg_mmap_faulted_end:
msg_mmap_fail:
    .ascii "EL0-USER: mmap failed\r\n"
msg_mmap_fail_end:
msg_pre_evict1_fail:
    .ascii "EL0-USER: resident page 1 mismatch\r\n"
msg_pre_evict1_fail_end:
msg_pre_evict2_fail:
    .ascii "EL0-USER: resident page 2 mismatch\r\n"
msg_pre_evict2_fail_end:
msg_first_touch_fail:
    .ascii "EL0-USER: first-touch data mismatch\r\n"
msg_first_touch_fail_end:
msg_evict_fail:
    .ascii "EL0-USER: eviction failed\r\n"
msg_evict_fail_end:
msg_swapin1_fail:
    .ascii "EL0-USER: first swap-in mismatch\r\n"
msg_swapin1_fail_end:
msg_swapin2_fail:
    .ascii "EL0-USER: second page mismatch\r\n"
msg_swapin2_fail_end:
msg_fb:
    .ascii "EL0-USER: fb draw ok\r\n"
msg_fb_end:
msg_probe:
    .ascii "EL0-USER: probing kernel VA 0x40080000\r\n"
msg_probe_end:
msg_readable:
    .ascii "EL0-USER: FAIL (kernel memory readable)\r\n"
msg_readable_end:
msg_fail:
    .ascii "EL0-USER: FAIL\r\n"
msg_fail_end:
    .align 8
fbinfo_buf:
    .skip 32                           // fb_info out {va,w,h,stride,fmt}

.global user_program_end
user_program_end:

#endif
