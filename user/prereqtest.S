// user/prereqtest.S — Combined kernel/EL0 acceptance suite for #112 & #118.
//
// Built only with -DPREREQ_SELFTEST (`make prereqelf`). Exercises in one run:
//   - TCB/slab/stack reaping across 12 create+exit cycles (> MAX_TASKS = 8, #112)
//   - CPACR_EL1.FPEN NEON enablement + q0..q3 preservation across yields (#118.1)
//   - >2 MB private slab at 0x4020000000 & shared SHM at 0x4030000000 (#118.2)
//   - IPC mailbox send/recv between background daemon & client (#118.3)
//   - SYS_FB_INFO + EL0 pixel write + SYS_FB_FLUSH + nonblock SYS_INPUT_READ (#118.3)

#ifdef PREREQ_SELFTEST

.equ SYS_EXIT,       0
.equ SYS_WRITE,      1
.equ SYS_YIELD,      2
.equ SYS_GETPID,     7
.equ SYS_FB_INFO,    9
.equ SYS_FB_FLUSH,   10
.equ SYS_INPUT_READ, 11
.equ SYS_IPC_SEND,   12
.equ SYS_IPC_RECV,   13
.equ SYS_SHM_MAP,    14

.section .text
.align 4

.global prereq_selftest_setup
.type prereq_selftest_setup, @function
prereq_selftest_setup:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    // Point active framebuffer at a 640x480 RAM canvas (0x48000000 in QEMU 512M RAM)
    movz x0, #0x4800, lsl #16
    mov x1, #640
    mov x2, #480
    mov x3, #2560
    bl fb_set_mode

    // 1. Reap stress (#112): spawn & exit 12 user tasks (> MAX_TASKS = 8) with
    //    kernel_stack_top = 0 (auto-allocated kernel stack).
    mov w19, #12
reap_loop:
    movz x0, #0x40, lsl #32          // USER_VA_BASE
    mov x1, #0                       // auto stack
    movz x2, #0x40, lsl #32
    movk x2, #0x1F, lsl #16
    bl task_create_user
    cmn x0, #1
    b.eq reap_fail
    mov x1, #0                       // exit code (#53)
    bl task_exit
    subs w19, w19, #1
    b.ne reap_loop

    adr x0, msg_reap_ok
    bl uart_puts

    // 2. Spawn background daemon (PID 1) and foreground harness client (PID 2).
    mov x20, #2
spawn_pair:
    movz x0, #0x40, lsl #32
    mov x1, #0
    movz x2, #0x40, lsl #32
    movk x2, #0x1F, lsl #16
    bl task_create_user
    cmn x0, #1
    b.eq reap_fail
    mov x19, x0                      // slot id (1 then 2)

    movz x9, #0x5000, lsl #16
    lsl x10, x19, #21
    add x9, x9, x10                  // slab PA = 0x50000000 + id * 2MB
    adrp x10, prereq_user_start
    add x10, x10, :lo12:prereq_user_start
    adrp x11, prereq_user_end
    add x11, x11, :lo12:prereq_user_end
copy_blob:
    cmp x10, x11
    b.hs copy_done
    ldrb w12, [x10], #1
    strb w12, [x9], #1
    b copy_blob
copy_done:
    subs x20, x20, #1
    b.ne spawn_pair

    dsb ish
    ic iallu
    dsb ish
    isb
    b setup_done

reap_fail:
    adr x0, msg_reap_fail
    bl uart_puts

setup_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ---- Embedded position-independent EL0 test program ---------------------
.section .text.user, "ax"
.align 4
.global prereq_user_start
prereq_user_start:
    mov x8, #SYS_GETPID
    svc #0
    cmp x0, #1
    b.eq daemon_main
    b client_main

// --- Background Daemon (PID 1): NEON context + blocking IPC_RECV + SHM ---
daemon_main:
    // Load recognizable NEON vectors into v0..v3
    mov w9, #0x1111
    movk w9, #0x1111, lsl #16
    dup v0.4s, w9
    mov w10, #0x2222
    movk w10, #0x2222, lsl #16
    dup v1.4s, w10
    add v2.4s, v0.4s, v1.4s          // v2 = 0x33333333 x4
    mov w11, #0x4444
    movk w11, #0x4444, lsl #16
    dup v3.4s, w11

    // Yield 3 times while Client overwrites its own v0..v3
    mov w19, #3
1:
    mov x8, #SYS_YIELD
    svc #0
    subs w19, w19, #1
    b.ne 1b

    // Verify v2 == 0x33333333 and v3 == 0x44444444
    umov w9, v2.s[3]
    movz w10, #0x3333
    movk w10, #0x3333, lsl #16
    cmp w9, w10
    b.ne u_fail
    umov w9, v3.s[2]
    movz w10, #0x4444
    movk w10, #0x4444, lsl #16
    cmp w9, w10
    b.ne u_fail

    mov x0, #1
    adr x1, msg_neon_d
    mov x2, #(msg_neon_d_end - msg_neon_d)
    bl u_write

    // Map shared SHM region 1 (4 MB at 0x4030000000)
    mov x0, #1
    movz x1, #0x0040, lsl #16        // 4 MB
    mov x8, #SYS_SHM_MAP
    svc #0
    cmp x0, #0
    b.lt u_fail
    mov x20, x0                      // shm VA

    // Block in IPC_RECV waiting for Client request
    sub sp, sp, #64
    add x0, sp, #0                   // &src_pid
    add x1, sp, #16                  // buf
    mov x2, #32
    mov x3, #0                       // blocking
    mov x8, #SYS_IPC_RECV
    svc #0
    cmp x0, #7
    b.ne u_fail

    // Verify shared memory magic written by Client ("AINA" = 0x41494E41)
    ldr w9, [x20]
    movz w10, #0x4E41
    movk w10, #0x4149, lsl #16
    cmp w9, w10
    b.ne u_fail

    // Write daemon reply magic ("READ" = 0x52454144) and send IPC reply
    movz w10, #0x4144
    movk w10, #0x5245, lsl #16
    str w10, [x20, #4]

    ldr w0, [sp, #0]                 // dst = Client src_pid
    adr x1, msg_ipc_rep
    mov x2, #6
    mov x8, #SYS_IPC_SEND
    svc #0
    cmp x0, #6
    b.ne u_fail
    add sp, sp, #64

    mov x0, #0
    mov x8, #SYS_EXIT
    svc #0
    b .

// --- Foreground Harness Client (PID 2): NEON + >2MB slab + IPC + FB + Input ---
client_main:
    // Load DIFFERENT NEON vectors into v0..v3 across yields
    mov w9, #0x5555
    movk w9, #0x5555, lsl #16
    dup v0.4s, w9
    mov w10, #0x2222
    movk w10, #0x2222, lsl #16
    dup v1.4s, w10
    add v2.4s, v0.4s, v1.4s          // v2 = 0x77777777 x4
    mov w11, #0x8888
    movk w11, #0x8888, lsl #16
    dup v3.4s, w11

    mov w19, #3
1:
    mov x8, #SYS_YIELD
    svc #0
    subs w19, w19, #1
    b.ne 1b

    umov w9, v2.s[0]
    movz w10, #0x7777
    movk w10, #0x7777, lsl #16
    cmp w9, w10
    b.ne u_fail

    mov x0, #1
    adr x1, msg_neon_c
    mov x2, #(msg_neon_c_end - msg_neon_c)
    bl u_write

    // Test >2 MB private slab: map 8 MB at 0x4020000000 and write at +6 MB
    mov x0, #0
    movz x1, #0x0080, lsl #16        // 8 MB
    mov x8, #SYS_SHM_MAP
    svc #0
    cmp x0, #0
    b.lt u_fail
    movz x9, #0x0060, lsl #16        // 6 MB offset
    add x21, x0, x9
    // Store "BIG:OK\r\n" at +6 MB and pass that pointer to sys_write!
    movz w9, #0x4942
    movk w9, #0x3A47, lsl #16        // "BIG:"
    str w9, [x21, #0]
    movz w9, #0x4B4F
    movk w9, #0x0A0D, lsl #16        // "OK\r\n"
    str w9, [x21, #4]
    mov x0, #1
    mov x1, x21
    mov x2, #8
    bl u_write
    cmp x0, #8
    b.ne u_fail

    // Map shared SHM (4 MB at 0x4030000000), write magic, send IPC to Daemon (PID 1)
    mov x0, #1
    movz x1, #0x0040, lsl #16
    mov x8, #SYS_SHM_MAP
    svc #0
    cmp x0, #0
    b.lt u_fail
    mov x20, x0

    movz w9, #0x4E41
    movk w9, #0x4149, lsl #16        // "AINA"
    str w9, [x20, #0]

    mov x0, #1                       // dst = Daemon PID 1
    adr x1, msg_ipc_req
    mov x2, #7
    mov x8, #SYS_IPC_SEND
    svc #0
    cmp x0, #7
    b.ne u_fail

    // Wait for Daemon IPC reply
    sub sp, sp, #64
    add x0, sp, #0
    add x1, sp, #16
    mov x2, #32
    mov x3, #0
    mov x8, #SYS_IPC_RECV
    svc #0
    cmp x0, #6
    b.ne u_fail
    ldr w9, [x20, #4]
    movz w10, #0x4144
    movk w10, #0x5245, lsl #16        // "READ"
    cmp w9, w10
    b.ne u_fail
    add sp, sp, #64

    mov x0, #1
    adr x1, msg_ipc_ok
    mov x2, #(msg_ipc_ok_end - msg_ipc_ok)
    bl u_write

    // Test SYS_FB_INFO + EL0 pixel write + SYS_FB_FLUSH
    sub sp, sp, #32
    mov x0, sp
    mov x8, #SYS_FB_INFO
    svc #0
    cbnz x0, u_fail
    ldr x9, [sp, #0]                 // fb VA
    ldr w10, [sp, #8]                // width == 640
    cmp w10, #640
    b.ne u_fail
    movz w11, #0x6AFF
    movk w11, #0xFF2B, lsl #16
    str w11, [x9]                    // EL0 write to mapped framebuffer!
    mov x8, #SYS_FB_FLUSH
    svc #0
    cbnz x0, u_fail
    add sp, sp, #32

    mov x0, #1
    adr x1, msg_fb_ok
    mov x2, #(msg_fb_ok_end - msg_fb_ok)
    bl u_write

    // Test non-blocking SYS_INPUT_READ(1) returns -EAGAIN (-11)
    mov x0, #1
    mov x8, #SYS_INPUT_READ
    svc #0
    cmn x0, #11
    b.ne u_fail

    mov x0, #1
    adr x1, msg_all_pass
    mov x2, #(msg_all_pass_end - msg_all_pass)
    bl u_write

    mov x0, #0
    mov x8, #SYS_EXIT
    svc #0
    b .

u_fail:
    mov x0, #1
    adr x1, msg_fail
    mov x2, #(msg_fail_end - msg_fail)
    bl u_write
    mov x0, #1
    mov x8, #SYS_EXIT
    svc #0
    b .

u_write:
    mov x8, #SYS_WRITE
    svc #0
    ret

msg_neon_d:      .ascii "PREREQ: NEON-DAEMON ok\r\n"
msg_neon_d_end:
msg_neon_c:      .ascii "PREREQ: NEON-CLIENT ok\r\n"
msg_neon_c_end:
msg_ipc_ok:      .ascii "PREREQ: IPC+SHM ok\r\n"
msg_ipc_ok_end:
msg_fb_ok:       .ascii "PREREQ: FB+FLUSH ok\r\n"
msg_fb_ok_end:
msg_all_pass:    .ascii "PREREQ-SELFTEST: PASS\r\n"
msg_all_pass_end:
msg_fail:        .ascii "PREREQ-SELFTEST: FAIL\r\n"
msg_fail_end:
msg_ipc_req:     .ascii "LLM:GEN"
msg_ipc_rep:     .ascii "TOK:OK"

.global prereq_user_end
prereq_user_end:

.section .rodata
msg_reap_ok:     .asciz "PREREQ: reap 12 tasks OK\r\n"
msg_reap_fail:   .asciz "PREREQ: reap FAIL\r\n"

#endif
