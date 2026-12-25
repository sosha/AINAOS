// One-to-one user-thread acceptance image (#170).
.equ THREAD_TCB_SIZE, 688

.section .text
.align 4
.global thread_selftest_setup
.type thread_selftest_setup, @function
thread_selftest_setup:
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    movz x0, #0x40, lsl #32
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #8, lsl #12
    movz x2, #0x40, lsl #32
    movk x2, #0x1F, lsl #16
    bl task_create_user
    cmp x0, #0
    b.lt thread_setup_fail
    mov x19, x0
    movz x20, #0x5000, lsl #16
    lsl x9, x19, #21
    add x20, x20, x9
    adrp x9, thread_user_blob
    add x9, x9, :lo12:thread_user_blob
    adrp x10, thread_user_blob_end
    add x10, x10, :lo12:thread_user_blob_end
1:
    cmp x9, x10
    b.hs 2f
    ldrb w11, [x9], #1
    strb w11, [x20], #1
    b 1b
2:
    dsb ish
    ic iallu
    dsb ish
    isb
    b thread_setup_done
thread_setup_fail:
    adr x0, thread_setup_fail_msg
    bl uart_puts
thread_setup_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size thread_selftest_setup, . - thread_selftest_setup

.section .text.user, "ax"
.align 4
.global thread_user_blob
thread_user_blob:
thread_user_main:
    // Start two sibling threads with separate user stacks and shared x0 arg.
    adr x0, thread_worker
    movz x1, #0x40, lsl #32
    movk x1, #0x1F, lsl #16
    movk x1, #0xE000
    mov x2, #100
    mov x8, #38
    svc #0
    cmp x0, #0
    b.le thread_test_fail
    mov x19, x0

    adr x0, thread_worker
    movz x1, #0x40, lsl #32
    movk x1, #0x1F, lsl #16
    movk x1, #0xD000
    mov x2, #100
    mov x8, #38
    svc #0
    cmp x0, #0
    b.le thread_test_fail
    mov x20, x0

    mov x0, x19
    adr x1, thread_status_one
    mov x8, #15
    svc #0
    cmp x0, x19
    b.ne thread_test_fail
    adr x9, thread_status_one
    ldr w9, [x9]
    cbnz w9, thread_test_fail
    mov x0, x20
    adr x1, thread_status_two
    mov x8, #15
    svc #0
    cmp x0, x20
    b.ne thread_test_fail
    adr x9, thread_status_two
    ldr w9, [x9]
    cbnz w9, thread_test_fail

    // Both sibling sends land in the shared process mailbox.
    adr x0, thread_ipc_src
    adr x1, thread_ipc_buf
    mov x2, #8
    mov x3, #1
    mov x8, #13
    svc #0
    cmp x0, #1
    b.ne thread_test_fail
    adr x9, thread_ipc_src
    ldr w9, [x9]
    cmp w9, #1
    b.ne thread_test_fail
    adr x0, thread_ipc_src
    adr x1, thread_ipc_buf
    mov x2, #8
    mov x3, #1
    mov x8, #13
    svc #0
    cmp x0, #1
    b.ne thread_test_fail

    adr x9, thread_shared_counter
    ldr x9, [x9]
    mov x10, #200
    cmp x9, x10
    b.ne thread_test_fail
    mov x0, #1
    adr x1, thread_pass_msg
    mov x2, #(thread_pass_msg_end - thread_pass_msg)
    bl thread_user_write
    mov x0, #0
    mov x8, #0
    svc #0
1:  b 1b

thread_test_fail:
    mov x0, #1
    adr x1, thread_fail_msg
    mov x2, #(thread_fail_msg_end - thread_fail_msg)
    bl thread_user_write
    mov x0, #1
    mov x8, #0
    svc #0
2:  b 2b

thread_worker:
    mov x19, x0                      // loop count
    mov x8, #7                       // sibling threads report process id 1
    svc #0
    cmp x0, #1
    b.ne thread_worker_fail
    adr x20, thread_shared_lock
    adr x21, thread_shared_counter
3:
    cbz x19, 7f
4:
    ldaxr x9, [x20]
    cbnz x9, 4b
    mov x10, #1
    stxr w11, x10, [x20]
    cbnz w11, 4b
    ldr x9, [x21]
    add x9, x9, #1
    str x9, [x21]
    stlr xzr, [x20]
    sub x19, x19, #1
    b 3b
7:
    mov x0, #1
    adr x1, thread_ipc_payload
    mov x2, #1
    mov x8, #12                       // IPC to process-group mailbox
    svc #0
    cmp x0, #1
    b.ne thread_worker_fail
    mov x0, #0
    mov x8, #0
    svc #0
8:  b 8b
thread_worker_fail:
    mov x0, #1
    mov x8, #0
    svc #0
9:  b 9b

thread_user_write:
    mov x8, #1
    svc #0
    ret

.balign 8
thread_status_one: .zero 4
thread_status_two: .zero 4
thread_ipc_src: .zero 4
thread_ipc_buf: .zero 8
thread_ipc_payload: .asciz "t"
.balign 8
thread_shared_lock: .zero 8
thread_shared_counter: .zero 8
thread_pass_msg: .asciz "THREADS_PASS\r\n"
thread_pass_msg_end:
thread_fail_msg: .asciz "THREADS_FAIL\r\n"
thread_fail_msg_end:
.global thread_user_blob_end
thread_user_blob_end:

.section .rodata
thread_setup_fail_msg: .asciz "THREAD_SETUP_FAIL\r\n"

