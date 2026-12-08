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
// syscall ABI.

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

    // hello through write(1, buf, len)
    adr x1, msg_hello
    mov x0, x1
    mov x1, #(msg_hello_end - msg_hello)
    bl u_write

    adr x1, msg_env
    mov x0, x1
    mov x1, #(msg_env_end - msg_env)
    bl u_write

    // "argv0=" + argv[0]
    adr x1, msg_argv
    mov x0, x1
    mov x1, #(msg_argv_end - msg_argv)
    bl u_write
    mov x0, x22
    bl u_strlen
    mov x1, x0
    mov x0, x22
    bl u_write
    adr x1, msg_crlf
    mov x0, x1
    mov x1, #2
    bl u_write

    // A string from the initialised .data segment.
    adr x1, msg_data
    mov x0, x1
    mov x1, #(msg_data_end - msg_data)
    bl u_write

    adr x1, msg_pass
    mov x0, x1
    mov x1, #(msg_pass_end - msg_pass)
    bl u_write

    mov x0, #0
    b u_exit

flat_fail:
    adr x1, msg_fail
    mov x0, x1
    mov x1, #(msg_fail_end - msg_fail)
    bl u_write
    mov x0, #1
    b u_exit

// u_write(x0 = buf, x1 = len) -> x0 = bytes written
u_write:
    mov x2, x1
    mov x1, x0
    mov x0, #1
    mov x8, #1
    svc #0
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

// u_exit(x0 = status)
u_exit:
    mov x8, #0
    svc #0
    b .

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

.section .data
.align 3
msg_data:
    .ascii "FLAT-USER: data segment ok\r\n"
msg_data_end:

.section .bss
.align 3
bss_word:
    .skip 8

#endif
