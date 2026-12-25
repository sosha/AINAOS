// kernel/exec/flat.S — flat AINA binary loader (issue #52).
//
// Loads a flat binary into a new user task's 2 MB slab (the address space built
// by #51), zeroes bss, builds the initial stack block and leaves the task READY.
//
// Format (little-endian, 32-byte header; see docs/hardware/flat-bin.md):
//
//   +0   u32  magic      0x414E4941 ("AINA" in file order)
//   +4   u32  version    1
//   +8   u64  entry      absolute user virtual address
//   +16  u32  text_size  code + rodata bytes
//   +20  u32  data_size  initialised data bytes
//   +24  u32  bss_size   zeroed data bytes
//   +28  u32  crc32      CRC-32/ISO-HDLC over the text+data payload
//
// flat_exec validates the header, sizes, entry and CRC *before* it touches the
// scheduler, so a corrupt image never creates a task. Only then does it create
// the task (which maps a private slab), copy the payload, zero bss and write the
// initial stack:
//
//   SP_EL0 -> [argc][argv0][NULL][NULL]      argc = 1, envp = empty
//
// Payload/stack layout inside the slab (PA = 0x50000000 + id*2 MB):
//
//   +0            text
//   +text         data
//   +text+data    bss
//   +0x1FFFC0     argv[0] string (NUL terminated)
//   +0x1FFF80     initial stack block (SP_EL0)
//
// Errors: -ENOEXEC (-8) for a malformed image (magic, version, size, entry,
// CRC), -EINVAL (-22) for an unusable argv[0], -ENOMEM (-12) when no TCB slot
// or user page table is available.

.equ H_MAGIC,   0
.equ H_VERSION, 4
.equ H_ENTRY,   8
.equ H_TEXT,    16
.equ H_DATA,    20
.equ H_BSS,     24
.equ H_CRC,     28
.equ H_SIZE,    32

.equ USER_VA_BASE,     0x0000004000000000
.equ USER_SLAB_SIZE,   0x200000
.equ USER_IMAGE_MAX,   0x1E0000      // leave 128 KB for the initial stack
.equ USER_PA_BASE,     0x50000000
.equ STACK_BLOCK_OFF,  0x1FFF80
.equ STACK_STRING_OFF, 0x1FFFC0

.equ ENOEXEC, -8
.equ ENOMEM,  -12
.equ EINVAL,  -22

.section .text
.align 4

// ------------------------------------------------------------
// flat_exec(x0 = image, x1 = image_len, x2 = kernel stack top,
//           x3 = argv[0] string or NULL)
//   -> x0 = task id (> 0), or a negative errno.
// ------------------------------------------------------------
.global flat_exec
.type flat_exec, @function
flat_exec:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // image
    mov x20, x1                      // image_len
    mov x21, x2                      // kernel stack top
    mov x22, x3                      // argv[0]
    cbnz x22, 1f
    adr x22, default_argv0
1:

    // ---- header ------------------------------------------------------
    cmp x20, #H_SIZE
    b.lo rej_size

    ldr w9, [x19, #H_MAGIC]
    mov w10, #0x4941
    movk w10, #0x414E, lsl #16
    cmp w9, w10
    b.ne rej_magic

    ldr w9, [x19, #H_VERSION]
    cmp w9, #1
    b.ne rej_version

    ldr w23, [x19, #H_TEXT]          // ldr wN zero-extends
    ldr w24, [x19, #H_DATA]
    ldr w25, [x19, #H_BSS]
    cbz x23, rej_size

    add x26, x23, x24                // payload = text + data
    add x27, x26, x25                // total image footprint
    sub x9, x20, #H_SIZE
    cmp x26, x9
    b.hi rej_size                    // header claims more than the file holds
    movz x9, #0x1E, lsl #16          // USER_IMAGE_MAX
    cmp x27, x9
    b.hi rej_size

    // ---- entry -------------------------------------------------------
    ldr x9, [x19, #H_ENTRY]
    movz x10, #0x40, lsl #32         // USER_VA_BASE
    cmp x9, x10
    b.lo rej_entry
    add x11, x10, x23
    cmp x9, x11
    b.hs rej_entry                   // entry must point into text

    // ---- argv[0] -----------------------------------------------------
    mov x0, x22
    bl flat_strlen
    cmn x0, #1
    b.eq rej_argv0
    mov x20, x0                      // x20 = argv[0] length

    // ---- CRC ---------------------------------------------------------
    mvn w0, wzr                      // 0xFFFFFFFF
    add x1, x19, #H_SIZE
    mov x2, x26
    bl flat_crc32
    mvn w0, w0                       // final xor
    ldr w9, [x19, #H_CRC]
    cmp w0, w9
    b.ne rej_crc

    // ---- create the process -----------------------------------------
    // The task is READY but cannot run until the caller yields, so filling the
    // slab after task_create_user is safe: new tasks are still READY, and
    // timer preemption only switches away from the currently running EL0 task.
    ldr x0, [x19, #H_ENTRY]
    mov x1, x21
    movz x2, #0x40, lsl #32          // initial SP_EL0 = base + STACK_BLOCK_OFF
    movz x9, #0xFF80
    movk x9, #0x1F, lsl #16
    add x2, x2, x9
    bl task_create_user
    cmn x0, #1
    b.eq rej_nomem
    mov x27, x0                      // task id

    movz x28, #0x5000, lsl #16       // slab PA
    lsl x9, x27, #21
    add x28, x28, x9

    // Copy text+data (the slab was just mapped; use the identity address).
    mov x0, x28
    add x1, x19, #H_SIZE
    mov x2, x26
    bl flat_memcpy

    // Zero everything after the payload: bss, alignment padding and the
    // initial stack area. A recycled slab must not leak a previous process's
    // data to the new one.
    movz x9, #0x20, lsl #16          // USER_SLAB_SIZE
    sub x1, x9, x26
    add x0, x28, x26
    bl flat_memzero

    // Make the new code visible to the instruction fetcher.
    dsb ish
    ic iallu
    dsb ish
    isb

    // argv[0] string at the top of the slab.
    movz x9, #0xFFC0
    movk x9, #0x1F, lsl #16          // STACK_STRING_OFF
    add x0, x28, x9
    mov x1, x22
    add x2, x20, #1                  // include the NUL
    bl flat_memcpy

    // Initial stack block: [argc][argv0][NULL][NULL].
    movz x9, #0xFF80
    movk x9, #0x1F, lsl #16          // STACK_BLOCK_OFF
    add x9, x28, x9
    mov x10, #1
    str x10, [x9, #0]                // argc
    movz x10, #0x40, lsl #32
    movz x11, #0xFFC0
    movk x11, #0x1F, lsl #16
    add x10, x10, x11                // user VA of argv[0]
    str x10, [x9, #8]                // argv[0]
    str xzr, [x9, #16]               // argv terminator
    str xzr, [x9, #24]               // envp terminator
    dsb ish

    adr x0, msg_loaded
    bl uart_puts
    mov x0, x27
    bl uart_putdec
    adr x0, msg_entry
    bl uart_puts
    ldr x0, [x19, #H_ENTRY]
    bl uart_puthex
    adr x0, msg_text
    bl uart_puts
    mov x0, x23
    bl uart_putdec
    adr x0, msg_data
    bl uart_puts
    mov x0, x24
    bl uart_putdec
    adr x0, msg_bss
    bl uart_puts
    mov x0, x25
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    mov x0, x27
    b flat_done

rej_magic:
    adr x0, msg_rej_magic
    b rej_common
rej_version:
    adr x0, msg_rej_version
    b rej_common
rej_size:
    adr x0, msg_rej_size
    b rej_common
rej_entry:
    adr x0, msg_rej_entry
    b rej_common
rej_crc:
    adr x0, msg_rej_crc
    b rej_common
rej_common:
    bl uart_puts
    mov x0, #ENOEXEC
    b flat_done
rej_argv0:
    adr x0, msg_rej_argv0
    bl uart_puts
    mov x0, #EINVAL
    b flat_done
rej_nomem:
    adr x0, msg_rej_nomem
    bl uart_puts
    mov x0, #ENOMEM

flat_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size flat_exec, . - flat_exec


// ------------------------------------------------------------
// flat_crc32(x0 = crc, x1 = data, x2 = len) -> x0
//   CRC-32/ISO-HDLC (reflected poly 0xEDB88320), no initial/final xor here.
// ------------------------------------------------------------
.type flat_crc32, @function
flat_crc32:
    mov w3, #0x8320
    movk w3, #0xEDB8, lsl #16        // 0xEDB88320
    cbz x2, 3f
1:
    ldrb w4, [x1], #1
    eor w0, w0, w4
    mov w5, #8
2:
    tbz w0, #0, 4f
    lsr w0, w0, #1
    eor w0, w0, w3
    b 5f
4:
    lsr w0, w0, #1
5:
    subs w5, w5, #1
    b.ne 2b
    subs x2, x2, #1
    b.ne 1b
3:
    ret
.size flat_crc32, . - flat_crc32


// flat_strlen(x0 = string) -> x0 = length, or -1 if it does not fit the
// 64-byte argv[0] slot (max 61 characters + NUL).
.type flat_strlen, @function
flat_strlen:
    mov x1, #0
1:
    ldrb w2, [x0, x1]
    cbz w2, 2f
    add x1, x1, #1
    cmp x1, #62
    b.lo 1b
    mov x0, #-1
    ret
2:
    mov x0, x1
    ret
.size flat_strlen, . - flat_strlen


// flat_memcpy(x0 = dst, x1 = src, x2 = len)
.type flat_memcpy, @function
flat_memcpy:
    cbz x2, 2f
1:
    ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:
    ret
.size flat_memcpy, . - flat_memcpy


// flat_memzero(x0 = dst, x1 = len)
.type flat_memzero, @function
flat_memzero:
    cbz x1, 2f
1:
    strb wzr, [x0], #1
    subs x1, x1, #1
    b.ne 1b
2:
    ret
.size flat_memzero, . - flat_memzero


// ---- acceptance self-test (only built with -DEXEC_SELFTEST) -------------
#ifdef EXEC_SELFTEST

.equ SELFTEST_SCRATCH, 0x40000

// flat_selftest() — load a copy with a corrupted CRC (must be rejected with
// -ENOEXEC and create nothing), then load the embedded image for real.
// start.S puts task 0 in an idle loop afterwards.
.global flat_selftest
.type flat_selftest, @function
flat_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    adrp x19, flat_image_start
    add x19, x19, :lo12:flat_image_start
    adrp x20, flat_image_end
    add x20, x20, :lo12:flat_image_end
    sub x21, x20, x19                // image length
    movz x9, #0x4, lsl #16           // SELFTEST_SCRATCH
    cmp x21, x9
    b.hi selftest_fail

    adrp x22, flat_scratch
    add x22, x22, :lo12:flat_scratch
    mov x0, x22
    mov x1, x19
    mov x2, x21
    bl flat_memcpy

    ldr w9, [x22, #H_CRC]            // corrupt the stored CRC
    eor w9, w9, #1
    str w9, [x22, #H_CRC]

    mov x0, x22
    mov x1, x21
    adrp x2, task_stacks
    add x2, x2, :lo12:task_stacks
    add x2, x2, #8, lsl #12          // task 1 kernel stack (32768)
    adr x3, argv0_bad
    bl flat_exec
    add x9, x0, #8                   // expected -ENOEXEC
    cbnz x9, selftest_fail
    adr x0, msg_crc_ok
    bl uart_puts

    mov x0, x19
    mov x1, x21
    adrp x2, task_stacks
    add x2, x2, :lo12:task_stacks
    add x2, x2, #8, lsl #12          // task 1 kernel stack (32768)
    adr x3, argv0_user
    bl flat_exec
    cmp x0, #1
    b.ne selftest_fail
    b selftest_done

selftest_fail:
    adr x0, msg_selftest_fail
    bl uart_puts

selftest_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size flat_selftest, . - flat_selftest

.section .bss
.align 4
flat_scratch:
    .skip SELFTEST_SCRATCH

.section .rodata
msg_crc_ok:
    .asciz "EXEC: self-test: bad CRC rejected\r\n"
msg_selftest_fail:
    .asciz "EXEC: self-test: FAIL\r\n"
argv0_bad:
    .asciz "bad.aina"
argv0_user:
    .asciz "hello.aina"
#endif

#ifdef INIT_SELFTEST
// init_selftest_setup() — boot the embedded EL0 init (#53) as PID 1. It is
// the first sched_alloc_slot user (only task 0 exists at this point), so
// flat_exec must return task 1; start.S then enables IRQs and yields into
// the supervisor loop. The init image spawns and supervises its services
// itself via SYS_EXEC/SYS_WAIT — this is the kernel's only job for PID 1.
.global init_selftest_setup
.type init_selftest_setup, @function
init_selftest_setup:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adrp x19, init_image_start
    add x19, x19, :lo12:init_image_start
    adrp x20, init_image_end
    add x20, x20, :lo12:init_image_end
    sub x21, x20, x19                // image length

    mov x0, x19
    mov x1, x21
    adrp x2, task_stacks
    add x2, x2, :lo12:task_stacks
    add x2, x2, #8, lsl #12          // task 1 kernel stack (32768)
    adr x3, argv0_init
    bl flat_exec
    cmp x0, #1
    b.ne init_setup_fail
    b init_setup_done
init_setup_fail:
    adr x0, msg_init_fail
    bl uart_puts
init_setup_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size init_selftest_setup, . - init_selftest_setup

.section .rodata
msg_init_fail:
    .asciz "INIT: kernel failed to launch PID 1\r\n"
argv0_init:
    .asciz "init"
#endif

.section .rodata
default_argv0:
    .asciz "app"
msg_loaded:
    .asciz "EXEC: loaded task "
msg_entry:
    .asciz " entry=0x"
msg_text:
    .asciz " text="
msg_data:
    .asciz " data="
msg_bss:
    .asciz " bss="
msg_crlf:
    .asciz "\r\n"
msg_rej_magic:
    .asciz "EXEC: rejected magic\r\n"
msg_rej_version:
    .asciz "EXEC: rejected version\r\n"
msg_rej_size:
    .asciz "EXEC: rejected size\r\n"
msg_rej_entry:
    .asciz "EXEC: rejected entry\r\n"
msg_rej_crc:
    .asciz "EXEC: rejected crc\r\n"
msg_rej_argv0:
    .asciz "EXEC: rejected argv0\r\n"
msg_rej_nomem:
    .asciz "EXEC: no free task slot\r\n"
