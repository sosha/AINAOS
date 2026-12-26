// user/lib/libaina.S — libaina: shared EL0 userland routines (#54).
//
// Pure AArch64 assembly, no libc. Link into a flat user binary by adding
// this file to its link line with -DLIBAINA_BUILD, e.g.:
//
//   $(CC) $(AARCH64_FLAGS) -DFLAT_USER_BUILD -DLIBAINA_BUILD \
//       -T user/flat.ld -o app.elf user/app.S user/lib/libaina.S
//
// Calling convention (AAPCS64 subset):
//   - Arguments in x0..x7 (w0.. for 32-bit values), result in x0.
//   - x19..x28 are callee-saved: every function here preserves them.
//   - Syscall wrappers set x8 = number, args in x0..x2, then `svc #0`;
//     the kernel returns the result (or a negative errno) in x0.
//     Syscall numbers mirror kernel/syscall.S (SYS_* table).
//   - String compares return the byte difference (a[i] - b[i]) in w0,
//     so sign tests (b.lt/b.ge) work; 0 means equal.
//   - Line endings are CRLF (the console is a CRLF terminal).
//
// Routines:
//   memory:  aina_memcpy, aina_memset, aina_memcmp
//   strings: aina_strlen, aina_strcmp, aina_strncmp
//   output:  aina_putc, aina_puts, aina_printf (%s %d %u %x %c %%), 
//   syscalls: aina_exit, aina_write, aina_read, aina_yield,
//             aina_getpid, aina_time_ns, aina_fb_info, aina_fb_flush,
//             aina_thread_create/yield/exit/join
//
// Compiled to an empty TU unless LIBAINA_BUILD is defined (the kernel
// payload find picks up user/ sources too; same pattern as flat_hello.S).

#ifdef LIBAINA_BUILD

.section .text
.align 4

// ---- thin syscall wrappers --------------------------------------------

// aina_exit(x0 = status) — SYS_EXIT (0). Never returns.
.global aina_exit
.type aina_exit, @function
aina_exit:
    mov x8, #0
    svc #0
1:  b 1b

// aina_write(x0 = fd, x1 = buf, x2 = len) -> x0 = bytes written / -errno.
.global aina_write
.type aina_write, @function
aina_write:
    mov x8, #1
    svc #0
    ret

// aina_read(x0 = fd, x1 = buf, x2 = len) -> x0 = bytes read / -errno.
// Blocks (yields in-kernel) until input is available or EOF.
.global aina_read
.type aina_read, @function
aina_read:
    mov x8, #5
    svc #0
    ret

// aina_yield() — SYS_YIELD (2). Voluntarily hand back the CPU slice.
.global aina_yield
.type aina_yield, @function
aina_yield:
    mov x8, #2
    svc #0
    ret

// aina_thread_create(x0=entry, x1=user_stack_top, x2=arg) -> thread id/-errno.
.global aina_thread_create
.type aina_thread_create, @function
aina_thread_create:
    mov x8, #38
    svc #0
    ret

// aina_thread_yield() — yield this thread's scheduler turn.
.global aina_thread_yield
.type aina_thread_yield, @function
aina_thread_yield:
    mov x8, #2
    svc #0
    ret

// aina_thread_exit(x0=status) — finish only the calling thread.
.global aina_thread_exit
.type aina_thread_exit, @function
aina_thread_exit:
    mov x8, #0
    svc #0
1:  b 1b

// aina_thread_join(x0=thread_id, x1=status_ptr_or_0) -> reaped thread id.
.global aina_thread_join
.type aina_thread_join, @function
aina_thread_join:
    mov x8, #15
    svc #0
    ret

// aina_getpid() -> x0 = pid. SYS_GETPID (7).
.global aina_getpid
.type aina_getpid, @function
aina_getpid:
    mov x8, #7
    svc #0
    ret

// aina_fb_info(x0 = out) -> 0 / -errno. SYS_FB_INFO (9).
// Fills out[0..23] = {u64 user_va, u32 width, u32 height, u32 stride,
// u32 fmt} and maps the framebuffer into this task's user window, so
// EL0 apps can draw by writing pixels directly at user_va (word =
// 0xAARRGGBB-ish kernel pixel format, e.g. brand orange 0xFF2B6AFF).
.global aina_fb_info
.type aina_fb_info, @function
aina_fb_info:
    mov x8, #9
    svc #0
    ret

// aina_fb_flush() -> 0. SYS_FB_FLUSH (10): cache clean + scanout
// trigger after direct FB writes. Windowed apps: composites the
// window surface into the frontbuffer first (kernel/win.S, #56).
.global aina_fb_flush
.type aina_fb_flush, @function
aina_fb_flush:
    mov x8, #10
    svc #0
    ret

// aina_touch_read(x0 = out{u32 type, u32 x, u32 y, u32 seq},
//                 x1 = nonblock) -> 0 / -errno. SYS_TOUCH_READ (35, #56).
// type: 1 = down, 2 = up; x/y are window-local panel coordinates.
// Only the window-owning task may read (-ESRCH otherwise); empty queue
// returns -EAGAIN when nonblock != 0, else blocks (yields) for an event.
.global aina_touch_read
.type aina_touch_read, @function
aina_touch_read:
    mov x8, #35
    svc #0
    ret

// aina_sleep(x0 = ms) — SYS_SLEEP (6): block at least x0 milliseconds.
.global aina_sleep
.type aina_sleep, @function
aina_sleep:
    mov x8, #6
    svc #0
    ret

// aina_time_ns() -> x0 = monotonic nanoseconds. SYS_TIME (8).
.global aina_time_ns
.type aina_time_ns, @function
aina_time_ns:
    mov x8, #8
    svc #0
    ret

// ---- memory ------------------------------------------------------------

// aina_memcpy(x0 = dst, x1 = src, x2 = n) -> x0 = dst. Overlap: undefined.
.global aina_memcpy
.type aina_memcpy, @function
aina_memcpy:
    mov x3, #0
1:
    cmp x3, x2
    b.hs 2f
    ldrb w4, [x1, x3]
    strb w4, [x0, x3]
    add x3, x3, #1
    b 1b
2:
    ret

// aina_memset(x0 = dst, w1 = byte, x2 = n) -> x0 = dst.
.global aina_memset
.type aina_memset, @function
aina_memset:
    mov x3, #0
1:
    cmp x3, x2
    b.hs 2f
    strb w1, [x0, x3]
    add x3, x3, #1
    b 1b
2:
    ret

// aina_memcmp(x0 = a, x1 = b, x2 = n) -> w0 = a[i]-b[i] sign, 0 if equal.
.global aina_memcmp
.type aina_memcmp, @function
aina_memcmp:
    mov x3, #0
1:
    cmp x3, x2
    b.hs 3f
    ldrb w4, [x0, x3]
    ldrb w5, [x1, x3]
    cmp w4, w5
    b.ne 2f
    add x3, x3, #1
    b 1b
2:
    sub w0, w4, w5
    ret
3:
    mov w0, wzr
    ret

// ---- strings -----------------------------------------------------------

// aina_strlen(x0 = s) -> x0 = length (excluding NUL).
.global aina_strlen
.type aina_strlen, @function
aina_strlen:
    mov x1, #0
1:
    ldrb w2, [x0, x1]
    cbz w2, 2f
    add x1, x1, #1
    b 1b
2:
    mov x0, x1
    ret

// aina_strcmp(x0 = a, x1 = b) -> w0 = a[i]-b[i], 0 if equal.
.global aina_strcmp
.type aina_strcmp, @function
aina_strcmp:
    mov x3, #0
1:
    ldrb w4, [x0, x3]
    ldrb w5, [x1, x3]
    cmp w4, w5
    b.ne 2f
    cbz w4, 3f
    add x3, x3, #1
    b 1b
2:
    sub w0, w4, w5
    ret
3:
    mov w0, wzr
    ret

// aina_strncmp(x0 = a, x1 = b, x2 = n) -> w0 = a[i]-b[i], 0 if equal
// within the first n bytes (or at a shared NUL).
.global aina_strncmp
.type aina_strncmp, @function
aina_strncmp:
    mov x3, #0
1:
    cmp x3, x2
    b.hs 3f
    ldrb w4, [x0, x3]
    ldrb w5, [x1, x3]
    cmp w4, w5
    b.ne 2f
    cbz w4, 3f
    add x3, x3, #1
    b 1b
2:
    sub w0, w4, w5
    ret
3:
    mov w0, wzr
    ret

// ---- output ------------------------------------------------------------

// aina_putc(w0 = ch) — write one byte to stdout (fd 1).
// NOTE: svc is inlined here (same pattern as user/sh u_putc); routing
// through a nested `bl aina_write` hangs on the second call under the
// execelf image for reasons not yet diagnosed — keep the svc inline.
.global aina_putc
.type aina_putc, @function
aina_putc:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    sub sp, sp, #16
    strb w19, [sp]
    mov x0, #1
    mov x1, sp
    mov x2, #1
    mov x8, #1
    svc #0
    add sp, sp, #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// aina_puts(x0 = s) -> x0 = bytes written. Writes s, then CRLF.
.global aina_puts
.type aina_puts, @function
aina_puts:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // cursor
    mov x20, #0                      // count
1:
    ldrb w0, [x19]
    cbz w0, 2f
    bl aina_putc
    add x19, x19, #1
    add x20, x20, #1
    b 1b
2:
    mov w0, #'\r'
    bl aina_putc
    mov w0, #'\n'
    bl aina_putc
    add x20, x20, #2
    mov x0, x20
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// aina_printf(x0 = fmt, x1..x7 = args) -> x0 = bytes written.
// Supported: %s (NUL-terminated string; NULL prints "(null)"),
// %d (signed 64-bit decimal), %u (unsigned decimal), %x (unsigned
// lowercase hex), %c (low byte), %% (literal %). Unknown conversions
// print literally (e.g. "%q"). Output goes to stdout, one syscall per
// character — adequate for a printf-lite. Args past x7 are unsupported.
.global aina_printf
.type aina_printf, @function
aina_printf:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    sub sp, sp, #96                  // vararg save area [0,64) + digits [64,96)
    str x1, [sp, #0]
    str x2, [sp, #8]
    str x3, [sp, #16]
    str x4, [sp, #24]
    str x5, [sp, #32]
    str x6, [sp, #40]
    str x7, [sp, #48]
    mov x19, x0                      // fmt cursor
    mov x20, sp                      // next-arg cursor
    mov x21, #0                      // total written
pf_loop:
    ldrb w22, [x19]
    cbz w22, pf_done
    cmp w22, #'%'
    b.ne pf_literal
    ldrb w22, [x19, #1]
    cbz w22, pf_literal              // trailing '%' at end: print it
    add x19, x19, #1                 // consume '%', x19 at conversion char
    cmp w22, #'%'
    b.eq pf_percent
    cmp w22, #'c'
    b.eq pf_char
    cmp w22, #'s'
    b.eq pf_string
    cmp w22, #'d'
    b.eq pf_signed
    cmp w22, #'u'
    b.eq pf_unsigned
    cmp w22, #'x'
    b.eq pf_hex
    // Unknown conversion: print '%' then the char, literally.
    mov w0, #'%'
    bl aina_putc
    add x21, x21, #1
    b pf_literal                     // x19 at the char; loop prints it
pf_percent:
    mov w0, #'%'
    bl aina_putc
    add x21, x21, #1
    add x19, x19, #1
    b pf_loop
pf_char:
    ldr x23, [x20]
    add x20, x20, #8
    mov w0, w23
    bl aina_putc
    add x21, x21, #1
    add x19, x19, #1
    b pf_loop
pf_string:
    ldr x24, [x20]
    add x20, x20, #8
    cbnz x24, 1f
    adr x24, pf_nullstr
1:
    ldrb w0, [x24]
    cbz w0, 2f
    bl aina_putc
    add x24, x24, #1
    add x21, x21, #1
    b 1b
2:
    add x19, x19, #1
    b pf_loop
pf_signed:
    ldr x23, [x20]
    add x20, x20, #8
    cmp x23, #0
    b.ge 1f
    mov w0, #'-'
    bl aina_putc
    add x21, x21, #1
    neg x23, x23                     // wraps fine for INT64_MIN (unsigned)
1:
    mov x24, #10
    b pf_number
pf_unsigned:
    ldr x23, [x20]
    add x20, x20, #8
    mov x24, #10
    b pf_number
pf_hex:
    ldr x23, [x20]
    add x20, x20, #8
    mov x24, #16
    b pf_number
pf_literal:
    mov w0, w22
    bl aina_putc
    add x21, x21, #1
    add x19, x19, #1
    b pf_loop
// pf_number: convert x23 in base x24 into the digit scratch (backwards
// from sp+96), then stream it out. Returns to pf_loop via pf_num_done.
pf_number:
    add x26, sp, #96                 // digit cursor (grows down)
    cmp x23, #0
    b.ne 1f
    sub x26, x26, #1
    mov w27, #'0'
    strb w27, [x26]
    b 3f
1:
    cmp x23, #0
    b.eq 3f
    udiv x25, x23, x24
    msub x27, x25, x24, x23          // digit = value - q*base
    cmp x27, #10
    b.lo 2f
    add x27, x27, #87                // 'a' - 10
    b 4f
2:
    add x27, x27, #48                // '0'
4:
    sub x26, x26, #1
    strb w27, [x26]
    mov x23, x25
    b 1b
3:
    add x27, sp, #96
5:
    cmp x26, x27
    b.hs 6f
    ldrb w0, [x26]
    bl aina_putc
    add x26, x26, #1
    add x21, x21, #1
    b 5b
6:
    add x19, x19, #1                 // consume conversion char
    b pf_loop
pf_done:
    mov x0, x21
    add sp, sp, #96
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
pf_nullstr:
    .asciz "(null)"

#endif // LIBAINA_BUILD
