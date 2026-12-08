// kernel/syscall.S — AArch64 system calls for AINAOS.
//
// Issue #51 [P6-01]: the EL0 ABI.
//
// Calling convention (AAPCS64):
//   svc #0
//   x8 = syscall number
//   x0-x5 = arguments, result in x0
//
// A syscall that fails returns -errno in x0:
//   -9  EBADF    bad file descriptor
//   -14 EFAULT   pointer outside the calling task's user address space
//   -38 ENOSYS   unknown syscall
//
// Implemented syscalls:
//   0: exit   (x0 = exit code)
//   1: write  (x0 = fd, x1 = buf, x2 = count) -> x0 = bytes written
//   2: yield  (no arguments)
//   3: peek   (x0 = register/index)             [monitor placeholder]
//   4: poke   (x0 = register/index, x1 = value) [monitor placeholder]
//   5: read   (x0 = fd, x1 = buf, x2 = count) -> x0 = bytes read
//   6: sleep  (x0 = milliseconds)
//   7: getpid () -> x0 = task id
//   8: time   () -> x0 = monotonic nanoseconds since boot
//
// User pointers are checked against the per-task 2 MB window defined in
// kernel/mm/mmu.S before the kernel dereferences them. A pointer outside the
// window is rejected with -EFAULT, so a bad pointer never faults the kernel.

// System call numbers (must match PLAN.md §3.6 and docs/hardware/el0.md)
.equ SYS_EXIT,   0
.equ SYS_WRITE,  1
.equ SYS_YIELD,  2
.equ SYS_PEEK,   3
.equ SYS_POKE,   4
.equ SYS_READ,   5
.equ SYS_SLEEP,  6
.equ SYS_GETPID, 7
.equ SYS_TIME,   8

.equ EFAULT, -14
.equ EBADF,  -9
.equ ENOSYS, -38

// TCB state values (from kernel/sched/sched.S)
.equ ST_EXITED, 4

// User virtual window (see kernel/mm/mmu.S). Every task maps its own slab
// here; the address itself is the same for all tasks.
.equ USER_VA_BASE, 0x0000004000000000
.equ USER_VA_END,  0x0000004000200000

.section .text
.align 4

.global syscall_dispatch
.type syscall_dispatch, @function
syscall_dispatch:
    // Save the frame pointer, link register and the callee-saved registers
    // this file uses (syscalls run on the task kernel stack and may yield).
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    cmp x8, #SYS_EXIT
    b.eq sys_exit
    cmp x8, #SYS_WRITE
    b.eq sys_write
    cmp x8, #SYS_YIELD
    b.eq sys_yield
    cmp x8, #SYS_PEEK
    b.eq sys_peek
    cmp x8, #SYS_POKE
    b.eq sys_poke
    cmp x8, #SYS_READ
    b.eq sys_read
    cmp x8, #SYS_SLEEP
    b.eq sys_sleep
    cmp x8, #SYS_GETPID
    b.eq sys_getpid
    cmp x8, #SYS_TIME
    b.eq sys_time

    mov x0, #ENOSYS
    b sys_return

// exit(x0 = exit code) — mark the current task EXITED and yield away.
sys_exit:
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    ldr x0, [x9]
    bl task_exit
    bl task_yield
    b .                              // an EXITED task is never resumed

// write(fd=x0, buf=x1, count=x2) -> x0 = bytes written
sys_write:
    cmp x0, #1
    b.eq 1f
    cmp x0, #2                       // stderr is the same UART
    b.ne sys_bad_fd
1:
    mov x19, x1                      // buf
    mov x20, x2                      // count
    mov x21, #0                      // bytes written

    mov x0, x1
    mov x1, x2
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT

    cbz x20, write_done
write_loop:
    ldrb w1, [x19], #1
    cbz w1, write_done               // keep the legacy NUL-terminated stop
    bl uart_putc                     // clobbers x0/x2/x4
    add x21, x21, #1
    sub x20, x20, #1
    cbnz x20, write_loop

write_done:
    mov x0, x21
    b sys_return

// read(fd=x0, buf=x1, count=x2) -> x0 = bytes read
// Blocking, byte at a time. Used by the shell/init later; the EL0 test does not
// call it, so an empty serial input simply spins.
sys_read:
    cbnz x0, sys_bad_fd              // only fd 0 (stdin) is readable

    mov x19, x1                      // buf
    mov x20, x2                      // count
    mov x21, #0                      // bytes read

    mov x0, x1
    mov x1, x2
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT

    cbz x20, read_done
read_wait:
    bl uart_getc_nb
    cmn w0, #1
    b.eq read_wait                   // no byte yet
    strb w0, [x19], #1
    add x21, x21, #1
    sub x20, x20, #1
    cbnz x20, read_wait

read_done:
    mov x0, x21
    b sys_return

// yield()
sys_yield:
    bl task_yield
    mov x0, #0
    b sys_return

// sleep(ms=x0)
sys_sleep:
    bl task_sleep
    mov x0, #0
    b sys_return

// getpid() -> current task id
sys_getpid:
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    ldr x0, [x9]
    b sys_return

// time() -> monotonic nanoseconds
sys_time:
    bl timer_uptime_ns
    b sys_return

// peek(x0 = register/index) -> placeholder
sys_peek:
    mov x0, #0
    b sys_return

// poke(x0 = register/index, x1 = value) -> placeholder
sys_poke:
    mov x0, #1
    b sys_return

sys_bad_fd:
    mov x0, #EBADF
sys_return:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size syscall_dispatch, . - syscall_dispatch


// ---- user pointer validation -------------------------------------------
// user_range_ok(x0 = ptr, x1 = len) -> x0 = 0 if [ptr, ptr+len) lies entirely
// inside the calling task's user window, or -EFAULT otherwise.
//
// The window is one 2 MB block that the per-task page table maps in full, so a
// range check is sufficient: every byte inside the window is mapped and every
// byte outside it is not.
.global user_range_ok
.type user_range_ok, @function
user_range_ok:
    movz x9, #0x40, lsl #32          // USER_VA_BASE
    cmp x0, x9
    b.lo ur_bad
    movz x10, #0x40, lsl #32         // USER_VA_END
    movk x10, #0x20, lsl #16
    add x11, x0, x1                  // end = ptr + len
    cmp x11, x0
    b.lo ur_bad                      // 64-bit wrap
    cmp x11, x10
    b.hi ur_bad
    mov x0, #0
    ret
ur_bad:
    mov x0, #EFAULT
    ret
.size user_range_ok, . - user_range_ok


// ---- copy helpers ------------------------------------------------------
// copy_from_user(x0 = kernel dst, x1 = user src, x2 = len) -> x0 = 0/-EFAULT
.global copy_from_user
.type copy_from_user, @function
copy_from_user:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    mov x21, x2                      // len
    mov x0, x1
    mov x1, x2
    bl user_range_ok
    cbnz x0, cfu_done

    cbz x21, cfu_ok
cfu_loop:
    ldrb w9, [x20], #1
    strb w9, [x19], #1
    subs x21, x21, #1
    b.ne cfu_loop
cfu_ok:
    mov x0, #0
cfu_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size copy_from_user, . - copy_from_user

// copy_to_user(x0 = user dst, x1 = kernel src, x2 = len) -> x0 = 0/-EFAULT
.global copy_to_user
.type copy_to_user, @function
copy_to_user:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    mov x21, x2                      // len
    mov x1, x2
    bl user_range_ok
    cbnz x0, ctu_done

    cbz x21, ctu_ok
ctu_loop:
    ldrb w9, [x20], #1
    strb w9, [x19], #1
    subs x21, x21, #1
    b.ne ctu_loop
ctu_ok:
    mov x0, #0
ctu_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size copy_to_user, . - copy_to_user
