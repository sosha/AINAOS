// kernel/syscall.S — AArch64 system calls for AINAOS.
// Provides: exit, write, yield, peek, poke, and other monitor commands.
//
// Calling convention (AAPCS64):
//   svc #0
//   x8 = syscall number
//   x0-x5 = args, return in x0
//
// Implemented syscalls:
//   0: exit   (x0 = exit code)
//   1: write  (x1 = fd, x2 = buf, x3 = count) -> x0 = bytes written
//   2: yield  (yield to next task)
//   3: peek   (x0 = register/index, returns value)
//   4: poke   (x0 = register/index, x1 = value -> success/failure)

// System call numbers (must match PLAN.md §3.6)
.equ SYS_EXIT, 0
.equ SYS_WRITE, 1
.equ SYS_YIELD, 2
.equ SYS_PEEK, 3
.equ SYS_POKE, 4

// TCB state values (from kernel/sched/sched.S)
.equ ST_EXITED, 4

// Import TCB state symbol from scheduler
// This will be resolved at link time against g_tcb_array TCB entries
// For now, we use direct offsets assuming 160-byte TCB layout

.global syscall_dispatch
.type syscall_dispatch, @function
syscall_dispatch:
    // Save registers
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Dispatch based on syscall number in x8
    cmp x8, #SYS_EXIT
    beq sys_exit

    cmp x8, #SYS_WRITE
    beq sys_write

    cmp x8, #SYS_YIELD
    beq sys_yield

    cmp x8, #SYS_PEEK
    beq sys_peek

    cmp x8, #SYS_POKE
    beq sys_poke

    // Unknown syscall - return -1 in x0
    mov x0, #0xffffffff
    b sys_return

// exit(x0 = exit code) — mark current task as EXITED and yield away
sys_exit:
    // Save exit code in x19 (callee-saved, survives task_exit/task_yield calls)
    mov x19, x0
    // Get current task ID
    adrp x1, g_current_task
    add x1, x1, :lo12:g_current_task
    ldr x0, [x1]           // x0 = current task id
    // Mark it EXITED
    bl task_exit
    // Yield to next task (will never come back to this EXITED task)
    bl task_yield
    // Should never reach here
    b .

// write(x1 = fd, x2 = buf, x3 = count) -> x0 = bytes written
// Simple UART output for fd=1 (stdout)
sys_write:
    // fd = x1, buf start = x2, count = x3
    cmp x1, #1
    bne .not_stdout
    // Output characters to UART until count exhausted.
    // Keep the counter in a callee-saved register: uart_putc clobbers x0 on the
    // 16550 path (it polls LSR into w0), so x0 cannot hold the byte count.
    mov x21, #0           // x21 = bytes written counter
    mov x19, x2           // x19 = buf (callee-saved)
    mov x20, x3           // x20 = count (callee-saved)

.write_loop:
    cbz x20, .write_done  // count == 0 -> done
    ldrb w1, [x19], #1    // load byte, post-increment buf
    cbz w1, .write_done   // NULL byte -> done
    bl uart_putc          // w1 = char, uart_putc clobbers x0,x2,x4
    add x21, x21, #1      // increment written count
    sub x20, x20, #1      // decrement remaining count
    b .write_loop

.write_done:
    mov x0, x21           // return bytes written in x0
    b sys_return

.not_stdout:
    mov x0, #0
    b sys_return

// yield() -> performs task yield
sys_yield:
    bl task_yield
    // task_yield returns the next task ID in x0, or 0 if no switch
    b .done_yield

.done_yield:

// peek(x0 = register/index) -> returns register value (placeholder)
sys_peek:
    // Placeholder: return 0
    mov x0, #0
    b .done_peek

.done_peek:

// poke(x0 = register/index, x1 = value) -> success/failure
sys_poke:
    // Placeholder: return success (1)
    mov x0, #1
    b .done_poke

.done_poke:

sys_return:
    ldp x29, x30, [sp], #16
    ret