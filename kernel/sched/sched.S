// kernel/sched/sched.S — Round-robin cooperative scheduler with context switch.
// Implements issue #24 [P2-05]: task_create, task_exit, task_yield,
// per-task stacks, idle/main task, and an assembly context switch that
// saves/restores x19-x28, x29, x30, sp, ELR_EL1, SPSR_EL1, TTBR0_EL1,
// TPIDR_EL0.
//
// Model: cooperative round-robin. A task calls task_yield() to hand control to
// the next READY task. The switch is a coroutine switch: we save the current
// task's resume point (x30) and sp into its TCB, then load the next task's
// resume point and sp and `ret` to it. Newly created tasks have x30 = entry
// point, so the first switch jumps straight into them. The timer IRQ does not
// call task_yield: it only ticks/re-arms and eret's back, so the coroutine
// switch is never mixed with an ISR return (issue #96).
//
// TCB layout (160 bytes, 16-byte aligned):
//   +0   : x19-x28   (10 * 8 = 80 bytes)
//   +80  : x29
//   +88  : x30 (resume point)
//   +96  : sp
//   +104 : elr_el1
//   +112 : spsr_el1
//   +120 : ttbr0_el1
//   +128 : tpidr_el0
//   +136 : task_id (4)
//   +140 : state (4)   // 0=UNUSED 1=RUNNING 2=READY 3=IDLE 4=EXITED 5=SLEEPING
//   +144 : stack_top (8)
//   +152 : wake_ns (8)   // absolute timer_uptime_ns() deadline for a sleeper
//   +160..+671 : NEON save area (Q0-Q31: 32 * 16 = 512 bytes)
//   +672 : fpsr (4)   +676 : fpcr (4)
//   +680 : ppid (4)   // parent task id, 0 = none/kernel (issue #53)
//   +684 : exstat (4) // exit status recorded at task_exit; valid while EXITED

.equ MAX_TASKS, 8

.equ TCB_X19,     0
.equ TCB_X29,     80
.equ TCB_X30,     88
.equ TCB_SP,      96
.equ TCB_ELR,     104
.equ TCB_SPSR,    112
.equ TCB_TTBR0,   120
.equ TCB_TPIDR,   128
.equ TCB_TASK_ID, 136
.equ TCB_STATE,   140
.equ TCB_STACK,   144
.equ TCB_WAKE,    152
.equ TCB_Q0,      160
.equ TCB_FPSR,    672
.equ TCB_FPCR,    676
.equ TCB_PPID,    680
.equ TCB_EXSTAT,  684
.equ TCB_SIZE,    688

.macro SAVE_NEON base
    stp q0,  q1,  [\base, #TCB_Q0 + 0]
    stp q2,  q3,  [\base, #TCB_Q0 + 32]
    stp q4,  q5,  [\base, #TCB_Q0 + 64]
    stp q6,  q7,  [\base, #TCB_Q0 + 96]
    stp q8,  q9,  [\base, #TCB_Q0 + 128]
    stp q10, q11, [\base, #TCB_Q0 + 160]
    stp q12, q13, [\base, #TCB_Q0 + 192]
    stp q14, q15, [\base, #TCB_Q0 + 224]
    stp q16, q17, [\base, #TCB_Q0 + 256]
    stp q18, q19, [\base, #TCB_Q0 + 288]
    stp q20, q21, [\base, #TCB_Q0 + 320]
    stp q22, q23, [\base, #TCB_Q0 + 352]
    stp q24, q25, [\base, #TCB_Q0 + 384]
    stp q26, q27, [\base, #TCB_Q0 + 416]
    stp q28, q29, [\base, #TCB_Q0 + 448]
    stp q30, q31, [\base, #TCB_Q0 + 480]
    mrs x10, fpsr
    str w10, [\base, #TCB_FPSR]
    mrs x10, fpcr
    str w10, [\base, #TCB_FPCR]
.endm

.macro RESTORE_NEON base
    ldp q0,  q1,  [\base, #TCB_Q0 + 0]
    ldp q2,  q3,  [\base, #TCB_Q0 + 32]
    ldp q4,  q5,  [\base, #TCB_Q0 + 64]
    ldp q6,  q7,  [\base, #TCB_Q0 + 96]
    ldp q8,  q9,  [\base, #TCB_Q0 + 128]
    ldp q10, q11, [\base, #TCB_Q0 + 160]
    ldp q12, q13, [\base, #TCB_Q0 + 192]
    ldp q14, q15, [\base, #TCB_Q0 + 224]
    ldp q16, q17, [\base, #TCB_Q0 + 256]
    ldp q18, q19, [\base, #TCB_Q0 + 288]
    ldp q20, q21, [\base, #TCB_Q0 + 320]
    ldp q22, q23, [\base, #TCB_Q0 + 352]
    ldp q24, q25, [\base, #TCB_Q0 + 384]
    ldp q26, q27, [\base, #TCB_Q0 + 416]
    ldp q28, q29, [\base, #TCB_Q0 + 448]
    ldp q30, q31, [\base, #TCB_Q0 + 480]
    ldr w10, [\base, #TCB_FPSR]
    msr fpsr, x10
    ldr w10, [\base, #TCB_FPCR]
    msr fpcr, x10
.endm

.equ ST_UNUSED,  0
.equ ST_RUNNING, 1
.equ ST_READY,   2
.equ ST_IDLE,    3
.equ ST_EXITED,  4
.equ ST_SLEEPING, 5

.section .bss
.align 12

.global g_tcb_array
g_tcb_array:
    .zero TCB_SIZE * MAX_TASKS

.global g_task_count
g_task_count:
    .zero 8

.global g_current_task
g_current_task:
    .zero 8

.global g_task_ticks
g_task_ticks:
    .zero 8

// Per-task stacks: task 0 (main) uses the boot stack; tasks 1..7 use these.
// 32 KiB each (stride 32768): AINA-FS syscalls run on the calling task's
// kernel stack and its helpers nest 4 KiB block buffers 2–3 deep
// (afs_write_file -> afs_get_or_alloc_block -> afs_alloc_block ≈ 13 KiB
// peak), which the old 4 KiB stacks would overflow (#53 FS surface).
.align 12
.global task_stacks
task_stacks:
    .skip 32768 * (MAX_TASKS - 1)

.global idle_stack_top
idle_stack_top:
    .skip 4096


.section .text
.align 4

// ------------------------------------------------------------
// task_yield — cooperative context switch to next READY task.
// ------------------------------------------------------------
.global task_yield
.type task_yield, @function
task_yield:
    // x30 = resume point in the calling task, sp = its stack. Save both
    // BEFORE any `bl` (which would clobber x30).
    adrp x0, g_current_task
    add x0, x0, :lo12:g_current_task
    ldr x0, [x0]                     // x0 = current task id
    adrp x1, g_tcb_array
    add x1, x1, :lo12:g_tcb_array
    mov x2, #TCB_SIZE
    mul x3, x0, x2                   // x3 = current * TCB_SIZE
    add x9, x1, x3                   // x9 = current TCB base

    // Save callee-saved + frame + resume state.
    stp x19, x20, [x9, #TCB_X19]
    stp x21, x22, [x9, #TCB_X19 + 16]
    stp x23, x24, [x9, #TCB_X19 + 32]
    stp x25, x26, [x9, #TCB_X19 + 48]
    stp x27, x28, [x9, #TCB_X19 + 64]
    str x29, [x9, #TCB_X29]
    str x30, [x9, #TCB_X30]          // resume point (still intact: no bl yet)
    mov x10, sp
    str x10, [x9, #TCB_SP]

    // Save system registers (for future preemptive use; harmless here).
    mrs x10, elr_el1
    str x10, [x9, #TCB_ELR]
    mrs x10, spsr_el1
    str x10, [x9, #TCB_SPSR]
    mrs x10, ttbr0_el1
    str x10, [x9, #TCB_TTBR0]
    mrs x10, tpidr_el0
    str x10, [x9, #TCB_TPIDR]
    SAVE_NEON x9

    // Mark the task we are leaving as READY (task 0 -> IDLE so it's not rescheduled by round-robin).
    ldr w10, [x9, #TCB_STATE]
    cmp w10, #ST_RUNNING
    b.ne 1f
    mov w10, #ST_READY
    cbnz x0, mark_ready
    mov w10, #ST_IDLE                 // task 0 (main/idle) -> IDLE
    str w10, [x9, #TCB_STATE]
    b 1f
mark_ready:
    str w10, [x9, #TCB_STATE]
1:
    // Increment tick counter.
    adrp x10, g_task_ticks
    add x10, x10, :lo12:g_task_ticks
    ldr x11, [x10]
    add x11, x11, #1
    str x11, [x10]

    // Round-robin: scan all tasks starting at (current+1) % MAX_TASKS, wrapping,
    // for the first READY task. Task 0 is IDLE after its first yield, so the
    // wrap never schedules it. Use a 32-bit load for TCB_TASK_ID: the field is
    // 4 bytes and the adjacent state field lives at +140 (issue #93).
    ldr w0, [x9, #TCB_TASK_ID]     // x0 = current task id (32-bit only)
    mov x6, x0                     // remember current id for the idle fallback
    add x0, x0, #1                 // start at current + 1
    cmp x0, #MAX_TASKS
    b.lt 2f
    mov x0, #0                     // wrap to task 0
2:
    mov x10, #0                    // candidates examined
scan_loop:
    cmp x10, #MAX_TASKS
    b.ge 3f                        // full wrap with no READY task
    mov x8, #TCB_SIZE
    mul x7, x0, x8                 // x7 = x0 * TCB_SIZE
    add x7, x1, x7                 // x7 = candidate TCB base
    ldr w8, [x7, #TCB_STATE]
    cmp w8, #ST_READY
    beq found_ready
    add x0, x0, #1                 // advance to next task id
    cmp x0, #MAX_TASKS
    b.lt 4f
    mov x0, #0                     // wrap
4:
    add x10, x10, #1
    b scan_loop

3:
    // No READY task found. If the current task just blocked (SLEEPING or
    // EXITED), switch to the idle task so it stops running; idle parks in wfi
    // and the timer IRQ will wake the sleeper. If we are already idle, there
    // is nothing to switch to.
    cbz x6, switch_done_noswitch
    mov x0, #0                     // fallback: idle task 0
    b found_ready

found_ready:
    // Recompute the TCB from x0 so both the scan path and the idle fallback
    // land on the right task. (The fallback jumps here with x7 still pointing
    // at the last candidate scanned.)
    mov x8, #TCB_SIZE
    mul x7, x0, x8
    add x7, x1, x7

    // Publish new current task id.
    adrp x8, g_current_task
    add x8, x8, :lo12:g_current_task
    str x0, [x8]

    // Mark next task as RUNNING. Use w10: x7 holds the next TCB base and must
    // survive until the context restore below.
    mov w10, #ST_RUNNING
    str w10, [x7, #TCB_STATE]

    // Restore next task's context.
    ldp x19, x20, [x7, #TCB_X19]
    ldp x21, x22, [x7, #TCB_X19 + 16]
    ldp x23, x24, [x7, #TCB_X19 + 32]
    ldp x25, x26, [x7, #TCB_X19 + 48]
    ldp x27, x28, [x7, #TCB_X19 + 64]
    ldr x29, [x7, #TCB_X29]
    ldr x30, [x7, #TCB_X30]
    ldr x10, [x7, #TCB_SP]
    mov sp, x10
    ldr x10, [x7, #TCB_ELR]
    msr elr_el1, x10
    ldr x10, [x7, #TCB_SPSR]
    msr spsr_el1, x10
    // Switch address space. Kernel-only tasks all share the kernel table, so
    // the expensive invalidate is skipped unless the base actually changes.
    ldr x10, [x7, #TCB_TTBR0]
    mrs x11, ttbr0_el1
    cmp x10, x11
    b.eq 5f
    msr ttbr0_el1, x10
    dsb ish
    tlbi vmalle1
    dsb ish
    isb
5:
    ldr x10, [x7, #TCB_TPIDR]
    msr tpidr_el0, x10
    RESTORE_NEON x7

    ret
switch_done_noswitch:
    // Nobody else ready and we are idle: resume the current task (no switch).
    ret


// sched_alloc_slot() -> x0 = free TCB index (1..MAX_TASKS-1) or -1,
//                         x1 = TCB base address (NEON area zeroed).
// Prefers ST_UNUSED first so exited tasks stay visible in `tasks` until slots
// fill up, then reclaims ST_EXITED slots (excluding g_current_task, issue #112).
.type sched_alloc_slot, @function
sched_alloc_slot:
    adrp x1, g_tcb_array
    add x1, x1, :lo12:g_tcb_array
    mov x2, #TCB_SIZE
    mov x0, #1
1:
    cmp x0, #MAX_TASKS
    b.ge 2f
    mul x4, x0, x2
    add x5, x1, x4
    ldr w6, [x5, #TCB_STATE]
    cbz w6, 5f
    add x0, x0, #1
    b 1b
2:
    // Pass 2: reclaim any ST_EXITED slot that is not currently active
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    ldr x9, [x9]
    mov x0, #1
3:
    cmp x0, #MAX_TASKS
    b.ge 4f
    cmp x0, x9
    b.eq 31f
    mul x4, x0, x2
    add x5, x1, x4
    ldr w6, [x5, #TCB_STATE]
    cmp w6, #ST_EXITED
    b.eq 5f
31:
    add x0, x0, #1
    b 3b
4:
    mov x0, #-1
    mov x1, #0
    ret
5:
    // Zero the NEON save area (+160..+688) for the chosen slot.
    add x9, x5, #TCB_Q0
    add x10, x5, #TCB_SIZE
6:
    stp xzr, xzr, [x9], #16
    cmp x9, x10
    b.lo 6b
    mov x1, x5
    ret

// ------------------------------------------------------------
// task_create(entry=x0, stack_top=x1) -> task_id in x0, or -1.
// ------------------------------------------------------------
.global task_create
.type task_create, @function
task_create:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // entry
    mov x20, x1                      // stack_top

    bl sched_alloc_slot
    cmp x0, #0
    b.lt create_fail
    mov x3, x0
    mov x5, x1
    cbnz x20, 1f
    adrp x20, task_stacks
    add x20, x20, :lo12:task_stacks
    add x20, x20, x3, lsl #15        // auto-allocate slot_id * 32768
1:

    // Zero scalar register save area.
    stp xzr, xzr, [x5, #TCB_X19]
    stp xzr, xzr, [x5, #TCB_X19 + 16]
    stp xzr, xzr, [x5, #TCB_X19 + 32]
    stp xzr, xzr, [x5, #TCB_X19 + 48]
    stp xzr, xzr, [x5, #TCB_X19 + 64]
    str xzr, [x5, #TCB_X29]
    str xzr, [x5, #TCB_WAKE]

    // x30 = entry (resume point for first switch).
    str x19, [x5, #TCB_X30]
    // sp = stack_top.
    str x20, [x5, #TCB_SP]
    // ELR = entry (for eret-based preemptive resume later).
    str x19, [x5, #TCB_ELR]
    // SPSR = EL1h, D/A/I/F masked (0x3c5).
    mov w6, #0x3c5
    str w6, [x5, #TCB_SPSR]
    // TTBR0 = current.
    mrs x6, ttbr0_el1
    str x6, [x5, #TCB_TTBR0]
    // TPIDR = 0.
    str xzr, [x5, #TCB_TPIDR]
    // task_id, state = READY, stack_base, ppid = creator (#53), exstat = 0.
    str w3, [x5, #TCB_TASK_ID]
    mov w6, #ST_READY
    str w6, [x5, #TCB_STATE]
    str x20, [x5, #TCB_STACK]
    adrp x6, g_current_task
    add x6, x6, :lo12:g_current_task
    ldr w6, [x6]
    str w6, [x5, #TCB_PPID]
    str wzr, [x5, #TCB_EXSTAT]

    // task_count++.
    adrp x6, g_task_count
    add x6, x6, :lo12:g_task_count
    ldr w7, [x6]
    add w7, w7, #1
    str w7, [x6]

    mov x0, x3                       // return task_id
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

create_fail:
    mov x0, #-1
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret


// ------------------------------------------------------------
// task_create_user(entry=x0, kernel_stack_top=x1, user_stack_top=x2)
//   -> task_id in x0, or -1.
//
// The task starts life as an ordinary coroutine whose resume point is
// user_trampoline. task_yield restores ELR_EL1 = entry, SPSR_EL1 = EL0t and the
// per-task TTBR0 before `ret`ing to the trampoline, which installs SP_EL0 and
// eret's to EL0.
//
// The kernel stack top is the task's SP_EL1: every EL0 -> EL1 exception lands
// on it, and task_yield saves/restores it like any other task stack.
// ------------------------------------------------------------
.global task_create_user
.type task_create_user, @function
task_create_user:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // user entry
    mov x20, x1                      // kernel stack top (0 = auto-allocate)
    mov x21, x2                      // user stack top

    bl sched_alloc_slot
    cmp x0, #0
    b.lt create_user_fail
    mov x22, x0
    mov x24, x1
    cbnz x20, user_slot_found
    adrp x20, task_stacks
    add x20, x20, :lo12:task_stacks
    add x20, x20, x22, lsl #15       // slot_id * 32768

user_slot_found:
    // Zero the register save area, leaving (x19, x20, x21) = (user_sp, entry, SPSR)
    // so user_trampoline installs ELR_EL1/SPSR_EL1/SP_EL0 atomically with IRQs masked.
    stp xzr, xzr, [x24, #TCB_X19 + 16]
    stp xzr, xzr, [x24, #TCB_X19 + 32]
    stp xzr, xzr, [x24, #TCB_X19 + 48]
    stp xzr, xzr, [x24, #TCB_X19 + 64]
    str xzr, [x24, #TCB_X29]
    str xzr, [x24, #TCB_WAKE]
    str x21, [x24, #TCB_X19]         // x19 = user stack top
    str x19, [x24, #TCB_X19 + 8]     // x20 = user entry PC
    mov w9, #0x340                   // EL0t, D/A/F masked, IRQs enabled
    str x9,  [x24, #TCB_X19 + 16]    // x21 = user SPSR_EL1

    str x20, [x24, #TCB_SP]
    str x20, [x24, #TCB_STACK]
    adrp x9, user_trampoline
    add x9, x9, :lo12:user_trampoline
    str x9, [x24, #TCB_X30]
    str x19, [x24, #TCB_ELR]
    mov w9, #0x340                   // EL0t, D/A/F masked, IRQs enabled
    str w9, [x24, #TCB_SPSR]
    str xzr, [x24, #TCB_TPIDR]

    // Build this task's level-1/level-2 tables.
    mov x0, x22
    bl user_space_create
    cbz x0, create_user_release
    str x0, [x24, #TCB_TTBR0]

    str w22, [x24, #TCB_TASK_ID]
    mov w9, #ST_READY
    str w9, [x24, #TCB_STATE]
    // ppid = creator task (#53): boot-time creates run as task 0, SYS_EXEC
    // children inherit the caller (init = PID 1) as parent. exstat starts 0;
    // sched_alloc_slot already zeroed +160..688, this store keeps it explicit.
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    ldr w9, [x9]
    str w9, [x24, #TCB_PPID]
    str wzr, [x24, #TCB_EXSTAT]

    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]

    mov x0, x22
    b create_user_done

create_user_release:
    str wzr, [x24, #TCB_STATE]
create_user_fail:
    mov x0, #-1
create_user_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size task_create_user, . - task_create_user

// First entry of a user task. Runs at EL1h on the task kernel stack after the
// coroutine switch; x19/x20/x21 hold (user_sp, entry, spsr) so masking IRQs
// protects the ELR_EL1/SPSR_EL1/eret window from timer IRQ clobbering.
.type user_trampoline, @function
user_trampoline:
    msr daifset, #2
    msr elr_el1, x20
    msr spsr_el1, x21
    msr sp_el0, x19
    mov x19, #0
    mov x20, #0
    mov x21, #0
    eret
.size user_trampoline, . - user_trampoline


// ------------------------------------------------------------
// task_exit(task_id=x0, exit_code=x1 in w1) — mark EXITED, record the exit
// status, decrement g_task_count (#112), and reparent any children to PID 1
// (#53 orphan adoption; to ppid 0 if PID 1 itself exits, leaving them
// kernel-owned). The slot stays EXITED — visible in `tasks` and reapable via
// task_reap — until the parent waits for it (or sched_alloc_slot reclaims it).
// ------------------------------------------------------------
.global task_exit
.type task_exit, @function
task_exit:
    mov x20, x0                      // x20 = task id
    mov x21, x1                      // x21 = exit code (low 32 bits kept)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x20                     // x19 = task id (survives bl below)
    mov x22, x21                     // x22 = exit code
    cbz x19, 1f
    cmp x19, #MAX_TASKS
    b.ge 1f
    adrp x1, g_tcb_array
    add x1, x1, :lo12:g_tcb_array
    mov x2, #TCB_SIZE
    mul x3, x19, x2
    add x1, x1, x3
    ldr w4, [x1, #TCB_STATE]
    cbz w4, 1f
    cmp w4, #ST_EXITED
    b.eq 1f
    mov w3, #ST_EXITED
    str w3, [x1, #TCB_STATE]
    str w22, [x1, #TCB_EXSTAT]       // exit status for task_reap/SYS_WAIT
    // Reparent children of the exiting task to PID 1 (#53): walk the table
    // and retarget every live slot whose ppid == x19. PID 1's own children
    // go to ppid 0 (kernel-owned) since there is no supervisor above PID 1.
    mov w5, #1                       // new ppid
    cmp x19, #1
    b.ne 2f
    mov w5, #0
2:
    adrp x6, g_tcb_array
    add x6, x6, :lo12:g_tcb_array
    mov x7, #0                       // index
3:
    cmp x7, #MAX_TASKS
    b.ge 4f
    cmp x7, x19
    b.eq 31f                         // never reparent the exiting task itself
    mov x8, #TCB_SIZE
    mul x8, x7, x8
    add x8, x6, x8
    ldr w9, [x8, #TCB_STATE]
    cbz w9, 31f                      // UNUSED slot: no children to adopt
    ldr w9, [x8, #TCB_PPID]
    cmp w9, w19
    b.ne 31f
    str w5, [x8, #TCB_PPID]          // adopted by PID 1 (orphan reaping, #53)
31:
    add x7, x7, #1
    b 3b
4:
    adrp x1, g_task_count
    add x1, x1, :lo12:g_task_count
    ldr w2, [x1]
    cmp w2, #1
    b.ls 1f
    sub w2, w2, #1
    str w2, [x1]
1:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret


// ------------------------------------------------------------
// task_reap(task_id=x0) -> x0 = exit status, or -1 if not EXITED (#53).
// Frees the slot (state -> UNUSED) so sched_alloc_slot can reuse it; the
// parent (SYS_WAIT) owns the decision to reap. g_task_count is untouched:
// task_exit already decremented it.
// ------------------------------------------------------------
.global task_reap
.type task_reap, @function
task_reap:
    cbz x0, 9f
    cmp x0, #MAX_TASKS
    b.ge 9f
    adrp x1, g_tcb_array
    add x1, x1, :lo12:g_tcb_array
    mov x2, #TCB_SIZE
    mul x3, x0, x2
    add x1, x1, x3
    ldr w4, [x1, #TCB_STATE]
    cmp w4, #ST_EXITED
    b.ne 9f
    ldr w0, [x1, #TCB_EXSTAT]
    str wzr, [x1, #TCB_STATE]        // UNUSED: slot free for reuse
    str wzr, [x1, #TCB_PPID]
    str wzr, [x1, #TCB_EXSTAT]
    ret
9:
    mov x0, #-1
    ret
.size task_reap, . - task_reap


// ------------------------------------------------------------
// task_kill(task_id=x0) -> x0 = 0 on success, -1 if no such live task (#53).
// Marks the task EXITED with the conventional 128+SIGKILL status (137) via
// task_exit, which also reparents its children to PID 1. Works on READY,
// RUNNING-elsewhere and SLEEPING tasks alike (cooperative scheduler: an
// EXITED task is simply never picked again).
// ------------------------------------------------------------
.global task_kill
.type task_kill, @function
task_kill:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbz x0, 9f
    cmp x0, #MAX_TASKS
    b.ge 9f
    adrp x1, g_tcb_array
    add x1, x1, :lo12:g_tcb_array
    mov x2, #TCB_SIZE
    mul x3, x0, x2
    add x1, x1, x3
    ldr w4, [x1, #TCB_STATE]
    cbz w4, 9f
    cmp w4, #ST_EXITED
    b.eq 9f
    mov x1, #137                     // 128 + SIGKILL(9)
    bl task_exit
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret
9:
    mov x0, #-1
    ldp x29, x30, [sp], #16
    ret
.size task_kill, . - task_kill


// ------------------------------------------------------------
// task_set_tick — record current tick (compat shim).
// ------------------------------------------------------------
.global task_set_tick
.type task_set_tick, @function
task_set_tick:
    adrp x0, g_task_ticks
    add x0, x0, :lo12:g_task_ticks
    ldr x1, [x0]
    str x1, [x0, #8]
    ret


// ------------------------------------------------------------
// task_sleep(ms=x0) — block the current task for at least x0 milliseconds.
//
// Stores an absolute nanosecond deadline in the TCB, marks the task SLEEPING,
// then yields. The timer IRQ calls sched_wake() on every tick to move it back
// to READY once the deadline has passed. Using a nanosecond deadline (rather
// than a raw tick count) guarantees the task never wakes early: the first tick
// at or after the deadline flips it READY, so the overshoot is at most one
// 100 Hz tick (10 ms). If nothing else is runnable, task_yield falls back to
// the idle task, which parks in wfi.
//
// Early-boot / IRQ-masked guard (2026-12-17 hardware no-boot): before
// sched_init has created task 0 and unmasked the timer PPI, a sleeper can
// never be woken — sched_wake only runs from the timer IRQ, and task_yield
// would park in the idle wfi forever. That hung the 2026-12-17 flash: #165's
// MMC PIO poll called task_sleep(1) from mmc_init, which runs BEFORE
// sched_init in start.S, at the very first eMMC data stall. So when the
// scheduler is not live yet (g_task_count == 0) or IRQs (the timer's) are
// masked, fall back to the busy udelay(ms*1000) spin: same wall time, no
// scheduler dependency. This keeps the #165 PIO yield safe in the pre-boot
// MMC/GPT/expdb phase while still yielding once the scheduler runs.
// ------------------------------------------------------------
.global task_sleep
.type task_sleep, @function
task_sleep:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // ms

    // Fallback when sleeping could never wake: no scheduler (sched_init not
    // run => g_task_count == 0) or IRQs masked (timer PPI can't fire
    // sched_wake). Busy-wait the same duration instead of parking.
    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr x9, [x9]
    cbz x9, task_sleep_spin
    mrs x10, daif
    tbnz x10, #7, task_sleep_spin    // I bit set => no timer ticks

    // Locate the current TCB in a callee-saved register (x20): the call to
    // timer_uptime_ns below clobbers the caller-saved scratch registers.
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    ldr x9, [x9]
    adrp x20, g_tcb_array
    add x20, x20, :lo12:g_tcb_array
    mov x10, #TCB_SIZE
    mul x10, x9, x10
    add x20, x20, x10                // x20 = current TCB

    // deadline = timer_uptime_ns() + ms * 1,000,000
    bl timer_uptime_ns
    movz x9, #0x4240
    movk x9, #0x000F, lsl #16        // 1,000,000 ns per ms
    mul x9, x19, x9
    add x9, x0, x9                   // absolute deadline in ns
    str x9, [x20, #TCB_WAKE]
    mov w9, #ST_SLEEPING
    str w9, [x20, #TCB_STATE]

    bl task_yield

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

task_sleep_spin:
    // Pre-scheduler / IRQ-masked fallback: udelay takes microseconds.
    // Reuses x19 (ms) — no TCB has been touched on this path.
    mov x0, x19
    movz x9, #0x3E8                  // 1000 us per ms
    mul x0, x0, x9
    bl udelay
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret


// ------------------------------------------------------------
// sched_wake — move every SLEEPING task whose deadline has passed to READY.
// Called from the timer IRQ. It only changes state; the cooperative switch
// happens on the next task_yield (issue #96).
// ------------------------------------------------------------
.global sched_wake
.type sched_wake, @function
sched_wake:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    bl timer_uptime_ns
    mov x19, x0                      // now (ns)

    adrp x21, g_tcb_array
    add x21, x21, :lo12:g_tcb_array
    mov x20, #0                      // index
1:
    cmp x20, #MAX_TASKS
    b.ge 2f
    mov x9, #TCB_SIZE
    mul x9, x20, x9
    add x9, x21, x9
    ldr w10, [x9, #TCB_STATE]
    cmp w10, #ST_SLEEPING
    b.ne 3f
    ldr x11, [x9, #TCB_WAKE]
    cmp x11, x19                     // wake_ns <= now ?
    b.hi 3f
    mov w10, #ST_READY
    str w10, [x9, #TCB_STATE]
3:
    add x20, x20, #1
    b 1b
2:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret


// ------------------------------------------------------------
// task_dump — print the task table over UART: id, state, sp, top, used.
// ------------------------------------------------------------
.global task_dump
.type task_dump, @function
task_dump:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x24, x29                     // live SP proxy for the running task

    adr x0, msg_task_hdr
    bl uart_puts

    adrp x19, g_tcb_array
    add x19, x19, :lo12:g_tcb_array
    mov x20, #0
dump_loop:
    cmp x20, #MAX_TASKS
    b.ge dump_done
    mov x0, #TCB_SIZE
    mul x21, x20, x0
    add x21, x19, x21
    ldr w22, [x21, #TCB_STATE]
    cbz w22, dump_next              // skip UNUSED slots

    adr x0, msg_task
    bl uart_puts
    mov x0, x20
    bl uart_puthex_min
    adr x0, msg_space
    bl uart_puts

    mov w0, w22
    bl task_state_name
    bl uart_puts

    adr x0, msg_sp
    bl uart_puts

    // SP: the live SP for the running task, the saved SP otherwise.
    ldr x0, [x21, #TCB_SP]
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    ldr x10, [x9]
    cmp x20, x10
    b.ne 1f
    mov x0, x24
1:
    mov x23, x0                      // x23 = sp
    bl uart_puthex

    adr x0, msg_top
    bl uart_puts
    ldr x0, [x21, #TCB_STACK]
    bl uart_puthex

    ldr x0, [x21, #TCB_STACK]
    sub x23, x0, x23                 // used = top - sp
    adr x0, msg_used
    bl uart_puts
    mov x0, x23
    bl uart_puthex_min

    adr x0, msg_nl
    bl uart_puts

dump_next:
    add x20, x20, #1
    b dump_loop

dump_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// task_state_name(w0 = state) → x0 = name string.
.global task_state_name
.type task_state_name, @function
task_state_name:
    cmp w0, #ST_UNUSED
    b.eq 1f
    cmp w0, #ST_RUNNING
    b.eq 2f
    cmp w0, #ST_READY
    b.eq 3f
    cmp w0, #ST_IDLE
    b.eq 4f
    cmp w0, #ST_EXITED
    b.eq 5f
    cmp w0, #ST_SLEEPING
    b.eq 6f
    adr x0, msg_state_unknown
    ret
1:  adr x0, msg_state_unused
    ret
2:  adr x0, msg_state_running
    ret
3:  adr x0, msg_state_ready
    ret
4:  adr x0, msg_state_idle
    ret
5:  adr x0, msg_state_exited
    ret
6:  adr x0, msg_state_sleeping
    ret


// ------------------------------------------------------------
// sched_init — set up main/idle task 0 as RUNNING, current = 0.
// ------------------------------------------------------------
.global sched_init
.type sched_init, @function
sched_init:
    adrp x0, g_tcb_array
    add x0, x0, :lo12:g_tcb_array
    // Task 0: state RUNNING, id 0, stack/entry filled on first yield.
    mov w1, #ST_RUNNING
    str w1, [x0, #TCB_STATE]
    str wzr, [x0, #TCB_TASK_ID]      // 4-byte: must not overlap state at +140
    adrp x2, __stack_top
    add x2, x2, :lo12:__stack_top
    str x2, [x0, #TCB_STACK]         // so task_dump can show stack usage
    str x2, [x0, #TCB_SP]

    adrp x1, g_task_count
    add x1, x1, :lo12:g_task_count
    mov w2, #1
    str w2, [x1]

    adrp x1, g_current_task
    add x1, x1, :lo12:g_current_task
    str xzr, [x1]
    ret


.size task_yield, . - task_yield
.size task_create, . - task_create
.size task_exit, . - task_exit
.size task_sleep, . - task_sleep
.size sched_wake, . - sched_wake
.size task_dump, . - task_dump
.size task_state_name, . - task_state_name
.size sched_init, . - sched_init

.section .rodata
msg_task_hdr:
    .asciz "Tasks (id state sp top used):\r\n"
msg_task:
    .asciz "task "
msg_space:
    .asciz " "
msg_sp:
    .asciz " sp=0x"
msg_top:
    .asciz " top=0x"
msg_used:
    .asciz " used=0x"
msg_nl:
    .asciz "\r\n"
msg_state_unused:   .asciz "UNUSED"
msg_state_running:  .asciz "RUNNING"
msg_state_ready:    .asciz "READY"
msg_state_idle:     .asciz "IDLE"
msg_state_exited:   .asciz "EXITED"
msg_state_sleeping: .asciz "SLEEPING"
msg_state_unknown:  .asciz "UNKNOWN"