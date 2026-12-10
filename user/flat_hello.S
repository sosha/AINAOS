// user/flat_hello.S — hello-world for the flat AINA binary loader (#52).
//
// Linked at 0x0000004000000000 (user/flat.ld) and wrapped by
// tools/mkainabin.py. The loader enters at _start with SP_EL0 pointing at the
// initial stack block:
//
//   [sp + 0]  argc            = 1
//   [sp + 8]  argv[0]         = "hello.aina"
//   [sp +16]  argv[] terminator (NULL)
//   [sp +24]  envp[] terminator (NULL)
//
// The program checks argc, argv, the NULL envp and zeroed .bss, reads a string
// from .data (proving the data segment was copied) and exits through the #51
// syscall ABI. All I/O and string work goes through libaina (#54,
// user/lib/libaina.S), whose routines are self-checked here before PASS.

#ifdef FLAT_USER_BUILD

.section .text
.align 4
.global _start
_start:
    mov x19, sp                      // initial stack block
    ldr x20, [x19]                   // argc
    add x21, x19, #8                 // argv
    ldr x22, [x21]                   // argv[0]
    add x23, x21, #16                // envp = argv + (argc + 1) * 8

    // .bss must be zero on entry; write it to prove the slab is writable.
    adrp x24, bss_word
    add x24, x24, :lo12:bss_word
    ldr w9, [x24]
    cbnz w9, flat_fail
    mov w9, #0x5a5a
    str w9, [x24]

    cmp x20, #1                      // argc == 1
    b.ne flat_fail
    cbnz x22, 1f
    b flat_fail
1:
    ldr x9, [x23]                    // envp[0] == NULL
    cbnz x9, flat_fail

    // hello through libaina write(1, buf, len) (#54)
    mov x0, #1
    adr x1, msg_hello
    mov x2, #(msg_hello_end - msg_hello)
    bl aina_write

    mov x0, #1
    adr x1, msg_env
    mov x2, #(msg_env_end - msg_env)
    bl aina_write

    // "argv0=" + argv[0]
    mov x0, #1
    adr x1, msg_argv
    mov x2, #(msg_argv_end - msg_argv)
    bl aina_write
    mov x0, x22
    bl aina_strlen
    mov x2, x0
    mov x1, x22
    mov x0, #1
    bl aina_write
    mov x0, #1
    adr x1, msg_crlf
    mov x2, #2
    bl aina_write

    // A string from the initialised .data segment.
    mov x0, #1
    adr x1, msg_data
    mov x2, #(msg_data_end - msg_data)
    bl aina_write

    // libaina self-checks (#54): memcpy/memset/strcmp/strncmp/printf.
    adr x0, libtest_buf
    adr x1, msg_data
    mov x2, #(msg_data_end - msg_data)
    bl aina_memcpy
    adr x0, libtest_buf
    adr x1, msg_data
    mov x2, #(msg_data_end - msg_data)
    bl aina_memcmp
    cbnz w0, flat_fail
    adr x0, libtest_buf
    mov w1, #0x41                  // 'A'
    mov x2, #4
    bl aina_memset
    adr x0, libtest_buf
    ldrb w9, [x0]
    cmp w9, #0x41
    b.ne flat_fail
    ldrb w9, [x0, #3]
    cmp w9, #0x41
    b.ne flat_fail
    adr x0, str_aina
    adr x1, str_aina
    bl aina_strcmp
    cbnz w0, flat_fail
    adr x0, str_aina
    adr x1, str_os
    bl aina_strcmp
    cmp w0, #0
    b.ge flat_fail                 // "aina" < "os"
    adr x0, str_aina
    adr x1, str_ainx
    mov x2, #3
    bl aina_strncmp
    cbnz w0, flat_fail             // first 3 bytes "ain" equal
    adr x0, str_aina
    adr x1, str_ainx
    mov x2, #4
    bl aina_strncmp
    cmp w0, #0
    b.ge flat_fail                 // 'a' < 'x' at byte 3
    adr x0, fmt_check
    adr x1, str_check
    mov x2, #42
    neg x2, x2
    mov x3, #0x2b
    mov w4, #'k'
    bl aina_printf
    adr x0, str_puts
    bl aina_puts

    mov x0, #1
    adr x1, msg_pass
    mov x2, #(msg_pass_end - msg_pass)
    bl aina_write

    mov x0, #0
    b aina_exit

flat_fail:
    mov x0, #1
    adr x1, msg_fail
    mov x2, #(msg_fail_end - msg_fail)
    bl aina_write
    mov x0, #1
    b aina_exit

.section .rodata
msg_hello:
    .ascii "FLAT-USER: hello from flat binary\r\n"
msg_hello_end:
msg_env:
    .ascii "FLAT-USER: argc=1 envp=NULL\r\n"
msg_env_end:
msg_argv:
    .ascii "FLAT-USER: argv0="
msg_argv_end:
msg_pass:
    .ascii "FLAT-USER: PASS\r\n"
msg_pass_end:
msg_fail:
    .ascii "FLAT-USER: FAIL\r\n"
msg_fail_end:
msg_crlf:
    .ascii "\r\n"
str_aina:
    .asciz "aina"
str_os:
    .asciz "os"
str_ainx:
    .asciz "ainx"
str_check:
    .asciz "check"
str_puts:
    .asciz "LIBAINA: puts ok"
fmt_check:
    .asciz "LIBAINA: %s %d %x %c\r\n"

.section .data
.align 3
msg_data:
    .ascii "FLAT-USER: data segment ok\r\n"
msg_data_end:

.section .bss
.align 3
bss_word:
    .skip 8
libtest_buf:
    .skip 64

#endif
