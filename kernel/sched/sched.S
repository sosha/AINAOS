// kernel/sched/sched.S — Round-robin cooperative scheduler with context switch.
// Implements issue #24 [P2-05]: task_create, task_exit, task_yield,
// per-task stacks, idle/main task, and an assembly context switch that
// saves/restores x19-x28, x29, x30, sp, ELR_EL1, SPSR_EL1, TTBR0_EL1,
// TPIDR_EL0.
//
// Model: fixed-priority round-robin with a 20 ms default quantum. Kernel
// tasks can yield cooperatively; the timer preempts EL0 tasks by suspending
// the fully-saved IRQ handler on that task's kernel stack. The switch itself
// remains a ret-based coroutine switch, so a preempted task resumes its IRQ
// handler and then eret's to its interrupted EL0 instruction.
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

// Fixed priorities: larger values win. Kernel tasks default to normal;
// EL0 UI/init tasks default high, while the LLM daemon is highest.
.equ SCHED_PRIO_BACKGROUND, 0
.equ SCHED_PRIO_NORMAL,     1
.equ SCHED_PRIO_HIGH,       2
.equ SCHED_PRIO_HIGHEST,    3
.equ SCHED_DEFAULT_QUANTUM, 2       // 2 x 10 ms timer ticks = 20 ms

.section .bss
.align 12

.global g_tcb_array
g_tcb_array:
    .zero TCB_SIZE * MAX_TASKS

.global g_task_count
g_task_count:
    .zero 8

// Per-CPU current task id (0 = idle). Indexed by MPIDR aff0.
// Kept as an array; use sched_current_task() to read the caller's CPU slot.
.global g_current_task
g_current_task:
    .zero 8 * 8

.global g_task_ticks
g_task_ticks:
    .zero 8

// --- SMP scheduler state (#182) -------------------------------------------
.global g_sched_lock
g_sched_lock:
    .zero 8                          // test-and-set spinlock (scheduler)

.global g_cpu_online_mask
g_cpu_online_mask:
    .zero 8                          // bitmask of CPUs available to tasks

.global g_percpu_need_resched
g_percpu_need_resched:
    .zero 8 * 8                      // per-CPU reschedule flag (IPI sets)

.global g_task_cpu
g_task_cpu:
    .zero 8 * MAX_TASKS              // task id -> assigned CPU

.global g_task_affinity
g_task_affinity:
    .zero 8 * MAX_TASKS              // task id -> allowed CPU bitmask

.global g_task_quantum_ticks
g_task_quantum_ticks:
    .zero 8 * MAX_TASKS              // configurable slice in 10 ms timer ticks
.global g_task_slice_used
g_task_slice_used:
    .zero 8 * MAX_TASKS              // timer ticks consumed in current slice
.global g_task_saved_daif
g_task_saved_daif:
    .zero 8 * MAX_TASKS              // interrupt mask saved with coroutine state
.global g_task_base_prio
g_task_base_prio:
    .zero 8 * MAX_TASKS              // configured priority before mutex donation
.global g_task_group_id
g_task_group_id:
    .zero 8 * MAX_TASKS              // shared address-space/process identity

.align 12
// Per-CPU idle contexts for secondary CPUs (c > 0). Same TCB prefix layout
// (x19-x28, x29, x30, sp) so the switch code can save/restore a parked
// secondary's idle loop context symmetrically with a task.
g_idle_tcb:
    .zero TCB_SIZE * 8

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
// task_yield — save the current coroutine and choose the highest-priority task.
// ------------------------------------------------------------
.global task_yield
.type task_yield, @function
task_yield:
    // Locate this CPU and the current task (0 = idle) without touching
    // callee-saved registers that still belong to the caller.
    mrs x9, mpidr_el1
    and x9, x9, #0xff                // x9 = cpu id
    adrp x10, g_current_task
    add x10, x10, :lo12:g_current_task
    ldr x11, [x10, x9, lsl #3]       // x11 = current task id
    adrp x12, g_tcb_array
    add x12, x12, :lo12:g_tcb_array
    mov x13, #TCB_SIZE
    mul x14, x11, x13
    add x12, x12, x14                // x12 = current TCB base (id 0 -> slot 0)

    // Save callee-saved + frame + resume state (before any clobber).
    stp x19, x20, [x12, #TCB_X19]
    stp x21, x22, [x12, #TCB_X19 + 16]
    stp x23, x24, [x12, #TCB_X19 + 32]
    stp x25, x26, [x12, #TCB_X19 + 48]
    stp x27, x28, [x12, #TCB_X19 + 64]
    str x29, [x12, #TCB_X29]
    str x30, [x12, #TCB_X30]
    mov x10, sp
    str x10, [x12, #TCB_SP]

    mrs x10, elr_el1
    str x10, [x12, #TCB_ELR]
    mrs x10, spsr_el1
    str x10, [x12, #TCB_SPSR]
    mrs x10, ttbr0_el1
    str x10, [x12, #TCB_TTBR0]
    mrs x10, tpidr_el0
    str x10, [x12, #TCB_TPIDR]
    SAVE_NEON x12

    // x19-x28 are now free scratch until the next context is restored.
    mov x22, x12                     // x22 = current TCB base
    mov x20, x11                     // x20 = current task id
    mov x21, x9                      // x21 = cpu id
    mrs x19, daif                    // save interrupt state
    adrp x9, g_task_saved_daif
    add x9, x9, :lo12:g_task_saved_daif
    str x19, [x9, x20, lsl #3]
    msr daifset, #2                  // mask IRQs across the critical section

    // Acquire the scheduler spinlock.
    adrp x9, g_sched_lock
    add x9, x9, :lo12:g_sched_lock
    mov w11, #1
1:
    ldaxr w10, [x9]
    cbnz w10, 1b
    stxr w12, w11, [x9]
    cbnz w12, 1b

    // Mark the task we are leaving as READY (task 0 -> IDLE so it is not
    // rescheduled by round-robin); SLEEPING/EXITED are left untouched.
    ldr w9, [x22, #TCB_STATE]
    cmp w9, #ST_RUNNING
    b.ne 2f
    mov w9, #ST_READY
    cbz x20, 3f
    b 4f
3:
    mov w9, #ST_IDLE
4:
    str w9, [x22, #TCB_STATE]
2:
    // Voluntary handoffs and timer preemptions both begin a fresh quantum.
    adrp x9, g_task_slice_used
    add x9, x9, :lo12:g_task_slice_used
    str xzr, [x9, x20, lsl #3]

    // Increment tick counter.
    adrp x9, g_task_ticks
    add x9, x9, :lo12:g_task_ticks
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]

    // Pick the next READY task allowed on this CPU (own queue first, then
    // steal from an overloaded CPU). Lock is held.
    mov x0, x21                      // cpu
    mov x1, x20                      // current id (round-robin start)
    bl sched_pick_locked             // x0 = next id (0 = none), x1 = next base
    mov x23, x0                      // x23 = next task id
    mov x22, x1                      // x22 = next context base

    cbnz x23, ty_have_task
    // No runnable task on this CPU.
    cbnz x21, ty_idle_ctx            // secondary CPU: use its idle context
    // CPU0 falls back to task 0 (idle) TCB.
    adrp x22, g_tcb_array
    add x22, x22, :lo12:g_tcb_array
    mov w9, #ST_RUNNING
    str w9, [x22, #TCB_STATE]
    b ty_publish
ty_idle_ctx:
    adrp x9, g_idle_tcb
    add x9, x9, :lo12:g_idle_tcb
    mov x10, #TCB_SIZE
    mul x10, x21, x10
    add x22, x9, x10
    b ty_publish
ty_have_task:
    mov w9, #ST_RUNNING
    str w9, [x22, #TCB_STATE]
ty_publish:
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    str x23, [x9, x21, lsl #3]

    // Release the lock and restore interrupts.
    adrp x9, g_sched_lock
    add x9, x9, :lo12:g_sched_lock
    stlr wzr, [x9]

    // Restore next context: idle context needs only the scalar registers,
    // while a real task also restores ELR/SPSR/TTBR0/TPIDR and NEON.
    // Keep the base in x9 so x19-x22 can be loaded from it.
    mov x9, x22
    cbnz x23, ty_restore_full
    cbnz x21, ty_restore_idle
ty_restore_full:
    ldp x19, x20, [x9, #TCB_X19]
    ldp x21, x22, [x9, #TCB_X19 + 16]
    ldp x23, x24, [x9, #TCB_X19 + 32]
    ldp x25, x26, [x9, #TCB_X19 + 48]
    ldp x27, x28, [x9, #TCB_X19 + 64]
    ldr x29, [x9, #TCB_X29]
    ldr x30, [x9, #TCB_X30]
    ldr x10, [x9, #TCB_SP]
    mov sp, x10
    ldr x10, [x9, #TCB_ELR]
    msr elr_el1, x10
    ldr x10, [x9, #TCB_SPSR]
    msr spsr_el1, x10
    ldr x10, [x9, #TCB_TTBR0]
    mrs x11, ttbr0_el1
    cmp x10, x11
    b.eq 5f
    dsb ishst
    msr ttbr0_el1, x10
    isb
    tlbi vmalle1is
    dsb ish
    isb
5:
    ldr x10, [x9, #TCB_TPIDR]
    msr tpidr_el0, x10
    RESTORE_NEON x9
    ldr w10, [x9, #TCB_TASK_ID]
    adrp x11, g_task_saved_daif
    add x11, x11, :lo12:g_task_saved_daif
    ldr x10, [x11, x10, lsl #3]
    msr daif, x10
    ret
ty_restore_idle:
    ldp x19, x20, [x9, #TCB_X19]
    ldp x21, x22, [x9, #TCB_X19 + 16]
    ldp x23, x24, [x9, #TCB_X19 + 32]
    ldp x25, x26, [x9, #TCB_X19 + 48]
    ldp x27, x28, [x9, #TCB_X19 + 64]
    ldr x29, [x9, #TCB_X29]
    ldr x30, [x9, #TCB_X30]
    ldr x10, [x9, #TCB_SP]
    mov sp, x10
    mov x10, #0x340                 // idle loop: IRQ enabled, D/A/F masked
    msr daif, x10
    ret
.size task_yield, . - task_yield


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

5:
    // Zero the NEON save area (+160..+688) for the chosen slot.
    add x9, x5, #TCB_Q0
    add x10, x5, #TCB_SIZE
6:
    stp xzr, xzr, [x9], #16
    cmp x9, x10
    b.lo 6b
    mov x1, x5                       // x1 = TCB base address
    ret
2:
    // Pass 2: reclaim any ST_EXITED slot that is not currently active
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x9, [x9, x10, lsl #3]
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
    b.eq 5b
31:
    add x0, x0, #1
    b 3b
4:
    mov x0, #-1
    mov x1, #0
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

    bl sched_alloc_slot              // x0 = task id, x1 = TCB base
    cmp x0, #0
    b.lt create_fail

    bl tele_task_reset              // clear per-task telemetry (#181); preserves x0/x1
    bl sched_task_reset_policy      // default 20 ms quantum
    bl sched_init_task_meta         // assigned CPU + affinity (#182); returns x0=id, preserves x1
    mov x3, x0                       // task id
    mov x5, x1                       // TCB pointer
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
    mrs x7, mpidr_el1
    and x7, x7, #0xff
    ldr x6, [x6, x7, lsl #3]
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
    bl tele_task_reset              // clear per-task telemetry (#181)
    bl sched_task_reset_policy      // default 20 ms quantum
    bl sched_init_task_meta         // assigned CPU + affinity (#182)
    mov x22, x0
    mov x24, x1
    mov x0, x22
    mov x1, #SCHED_PRIO_HIGH
    bl task_set_priority            // user tasks default high for UI latency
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
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x9, [x9, x10, lsl #3]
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
    mov x0, x22                      // initial user argument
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
    // Release a buddy-backed private user slab before the task dies (#168).
    mov x0, x19
    bl user_unmap_big
    adrp x1, g_tcb_array
    add x1, x1, :lo12:g_tcb_array
    mov x2, #TCB_SIZE
    mul x3, x19, x2
    add x1, x1, x3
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
// Before the scheduler exists or while IRQs are masked, no timer IRQ can
// wake a sleeping task. Use bounded udelay chunks in those contexts instead.
// ------------------------------------------------------------
.global task_sleep
.type task_sleep, @function
task_sleep:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // ms

    // The timer is the only wake source. Avoid marking a task SLEEPING when
    // there is no scheduler state yet or when the timer IRQ is masked.
    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr x9, [x9]
    cbz x9, task_sleep_spin
    mrs x10, daif
    tbnz x10, #7, task_sleep_spin    // DAIF.I=1: timer IRQ cannot run

    // Locate the current TCB in a callee-saved register (x20): the call to
    // timer_uptime_ns below clobbers the caller-saved scratch registers.
    mrs x9, mpidr_el1
    and x9, x9, #0xff
    adrp x10, g_current_task
    add x10, x10, :lo12:g_current_task
    ldr x9, [x10, x9, lsl #3]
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
    // Keep each udelay request <= 1 second so ms-to-us conversion cannot
    // overflow; preserve the full requested duration across bounded chunks.
    mov x20, x19
task_sleep_spin_loop:
    cbz x20, task_sleep_spin_done
    mov x0, #1000                    // maximum chunk in milliseconds
    cmp x20, x0
    csel x0, x20, x0, ls
    sub x20, x20, x0
    mov x9, #1000                    // microseconds per millisecond
    mul x0, x0, x9
    bl udelay
    b task_sleep_spin_loop
task_sleep_spin_done:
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
    stp x23, x24, [sp, #-16]!

    // Acquire scheduler lock (IRQs are already masked in the IRQ path, but
    // save/restore DAIF for callers that might not be).
    mrs x23, daif
    msr daifset, #2
    adrp x9, g_sched_lock
    add x9, x9, :lo12:g_sched_lock
    mov w11, #1
1:
    ldaxr w10, [x9]
    cbnz w10, 1b
    stxr w12, w11, [x9]
    cbnz w12, 1b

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
    adrp x9, g_sched_lock
    add x9, x9, :lo12:g_sched_lock
    stlr wzr, [x9]
    msr daif, x23
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret


// sched_task_reset_policy(x0 = task id) — initialise priority quantum
// accounting after slot allocation.
.global sched_task_reset_policy
.type sched_task_reset_policy, @function
sched_task_reset_policy:
    cmp x0, #MAX_TASKS
    b.hs 1f
    adrp x9, g_task_quantum_ticks
    add x9, x9, :lo12:g_task_quantum_ticks
    mov x10, #SCHED_DEFAULT_QUANTUM
    str x10, [x9, x0, lsl #3]
    adrp x9, g_task_slice_used
    add x9, x9, :lo12:g_task_slice_used
    str xzr, [x9, x0, lsl #3]
    adrp x9, g_task_saved_daif
    add x9, x9, :lo12:g_task_saved_daif
    mov x10, #0x340                 // start tasks with IRQs enabled
    str x10, [x9, x0, lsl #3]
    adrp x9, g_task_base_prio
    add x9, x9, :lo12:g_task_base_prio
    mov x10, #SCHED_PRIO_NORMAL
    str x10, [x9, x0, lsl #3]
    adrp x9, g_task_group_id
    add x9, x9, :lo12:g_task_group_id
    str x0, [x9, x0, lsl #3]
1:  ret
.size sched_task_reset_policy, . - sched_task_reset_policy

// task_set_priority(x0 = task id, x1 = 0..3) -> 0 or -1.
// 0=background, 1=normal, 2=interactive, 3=highest.
.global task_set_priority
.type task_set_priority, @function
task_set_priority:
    stp x29, x30, [sp, #-16]!
    cmp x0, #MAX_TASKS
    b.hs 1f
    cmp x1, #SCHED_PRIO_HIGHEST
    b.hi 1f
    adrp x9, g_task_base_prio
    add x9, x9, :lo12:g_task_base_prio
    str x1, [x9, x0, lsl #3]
    bl mutex_pi_recompute_task
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret
1:  mov x0, #-1
    ldp x29, x30, [sp], #16
    ret
.size task_set_priority, . - task_set_priority

// sched_current_group() -> process/address-space leader ID.
.global sched_current_group
.type sched_current_group, @function
sched_current_group:
    mrs x9, mpidr_el1
    and x9, x9, #0xff
    adrp x10, g_current_task
    add x10, x10, :lo12:g_current_task
    ldr x10, [x10, x9, lsl #3]
    adrp x9, g_task_group_id
    add x9, x9, :lo12:g_task_group_id
    ldr x0, [x9, x10, lsl #3]
    ret
.size sched_current_group, . - sched_current_group

// thread_create_user(entry=x0, user_stack_top=x1, arg=x2) -> thread id/-1.
// Threads are scheduler tasks with independent kernel/user stacks and TCBs,
// but share the creator's TTBR0 and process group. x22 is the initial EL0 x0.
.global thread_create_user
.type thread_create_user, @function
thread_create_user:
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x29, x30, [sp, #-16]!
    mov x19, x0                      // entry
    mov x20, x1                      // user stack top
    mov x21, x2                      // initial arg
    bl sched_current_task
    mov x22, x0                      // creator thread id
    adrp x9, g_task_group_id
    add x9, x9, :lo12:g_task_group_id
    ldr x23, [x9, x22, lsl #3]       // shared process group id
    adrp x9, g_tcb_array
    add x9, x9, :lo12:g_tcb_array
    mov x10, #TCB_SIZE
    madd x9, x22, x10, x9
    ldr x24, [x9, #TCB_TTBR0]        // creator address space

    mov x0, x19
    mov x1, #0                       // allocate a private kernel stack
    mov x2, x20
    bl task_create_user
    cmp x0, #0
    b.lt thread_create_done
    mov x25, x0                      // new TID
    mov x0, x22
    bl tele_task_prio
    mov x1, x0
    mov x0, x25
    bl task_set_priority            // inherit creator's effective priority

    adrp x9, g_tcb_array
    add x9, x9, :lo12:g_tcb_array
    mov x10, #TCB_SIZE
    madd x9, x25, x10, x9
    str x24, [x9, #TCB_TTBR0]        // shared user address space
    str x21, [x9, #TCB_X19 + 24]     // first-entry argument x0
    str w22, [x9, #TCB_PPID]         // joinable by creator
    adrp x10, g_task_group_id
    add x10, x10, :lo12:g_task_group_id
    str x23, [x10, x25, lsl #3]
    mov x0, x25
thread_create_done:
    ldp x29, x30, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ret
.size thread_create_user, . - thread_create_user

// task_set_timeslice_ms(x0 = task id, x1 = milliseconds) -> 0 or -1.
// Timer resolution is 10 ms; requests are rounded up to whole timer ticks.
.global task_set_timeslice_ms
.type task_set_timeslice_ms, @function
task_set_timeslice_ms:
    cmp x0, #MAX_TASKS
    b.hs 1f
    cmp x1, #10
    b.lo 1f
    cmp x1, #1000
    b.hi 1f
    add x1, x1, #9
    mov x2, #10
    udiv x1, x1, x2
    adrp x9, g_task_quantum_ticks
    add x9, x9, :lo12:g_task_quantum_ticks
    str x1, [x9, x0, lsl #3]
    mov x0, #0
    ret
1:  mov x0, #-1
    ret
.size task_set_timeslice_ms, . - task_set_timeslice_ms

// sched_timer_preempt_check() -> x0=1 when an eligible task outranks the
// current EL0 task, or an equal-priority peer is ready and its quantum ended.
.global sched_timer_preempt_check
.type sched_timer_preempt_check, @function
sched_timer_preempt_check:
    mrs x9, mpidr_el1
    and x9, x9, #0xff
    adrp x10, g_current_task
    add x10, x10, :lo12:g_current_task
    ldr x10, [x10, x9, lsl #3]
    cbz x10, sched_preempt_no

    adrp x11, g_tele_task_prio
    add x11, x11, :lo12:g_tele_task_prio
    ldr x11, [x11, x10, lsl #3]    // running priority
    adrp x12, g_task_quantum_ticks
    add x12, x12, :lo12:g_task_quantum_ticks
    ldr x12, [x12, x10, lsl #3]
    cbnz x12, 1f
    mov x12, #SCHED_DEFAULT_QUANTUM
1:  adrp x13, g_task_slice_used
    add x13, x13, :lo12:g_task_slice_used
    ldr x14, [x13, x10, lsl #3]
    add x14, x14, #1
    str x14, [x13, x10, lsl #3]
    cmp x14, x12
    cset w14, hs
    cbz w14, 2f
    str xzr, [x13, x10, lsl #3]
2:  mov x15, #1
3:  cmp x15, #MAX_TASKS
    b.hs sched_preempt_no
    cmp x15, x10
    b.eq 5f
    mov x16, #TCB_SIZE
    mul x16, x15, x16
    adrp x17, g_tcb_array
    add x17, x17, :lo12:g_tcb_array
    add x17, x17, x16
    ldr w16, [x17, #TCB_STATE]
    cmp w16, #ST_READY
    b.ne 5f
    adrp x16, g_task_affinity
    add x16, x16, :lo12:g_task_affinity
    ldr x17, [x16, x15, lsl #3]
    mov x18, #1
    lsl x18, x18, x9
    tst x17, x18
    b.eq 5f
    adrp x16, g_tele_task_prio
    add x16, x16, :lo12:g_tele_task_prio
    ldr x17, [x16, x15, lsl #3]
    cmp x17, x11
    b.hi sched_preempt_yes
    b.lo 5f
    cbnz w14, sched_preempt_yes
5:  add x15, x15, #1
    b 3b
sched_preempt_yes:
    mov x0, #1
    ret
sched_preempt_no:
    mov x0, #0
    ret
.size sched_timer_preempt_check, . - sched_timer_preempt_check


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

    adr x0, msg_prio
    bl uart_puts
    mov x0, x20
    bl tele_task_prio
    bl uart_putdec

    adr x0, msg_cpu
    bl uart_puts
    mov x0, x20
    bl tele_task_ticks
    bl uart_putdec

    adr x0, msg_sp
    bl uart_puts

    // SP: the live SP for the running task, the saved SP otherwise.
    ldr x0, [x21, #TCB_SP]
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    ldr x10, [x9, x10, lsl #3]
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
    stp x29, x30, [sp, #-16]!
    mov x29, sp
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
    str xzr, [x1]                    // CPU0 current = 0 (idle task 0)

    // CPU0 is always online; secondaries are added by smp_init (#182).
    adrp x1, g_cpu_online_mask
    add x1, x1, :lo12:g_cpu_online_mask
    mov x2, #1
    str x2, [x1]

    mov x0, #0
    bl tele_task_reset
    mov x0, #0
    bl sched_task_reset_policy

    // Enable the reschedule IPI (SGI 0) on the boot CPU (#182).
    mov x0, #0
    mov x1, #0x40
    bl gic_route
    ldp x29, x30, [sp], #16
    ret


.size task_yield, . - task_yield
.size task_create, . - task_create
.size task_exit, . - task_exit
.size task_sleep, . - task_sleep
.size sched_wake, . - sched_wake
.size task_dump, . - task_dump
.size task_state_name, . - task_state_name
.size sched_init, . - sched_init


// ------------------------------------------------------------
// SMP scheduler helpers (#182)
// ------------------------------------------------------------

// sched_current_task() -> x0 = calling CPU's current task id (0 = idle).
.global sched_current_task
.type sched_current_task, @function
sched_current_task:
    mrs x9, mpidr_el1
    and x9, x9, #0xff
    adrp x10, g_current_task
    add x10, x10, :lo12:g_current_task
    ldr x0, [x10, x9, lsl #3]
    ret
.size sched_current_task, . - sched_current_task

// sched_cpu_id() -> x0 = callee's MPIDR aff0 (logical CPU number).
.global sched_cpu_id
.type sched_cpu_id, @function
sched_cpu_id:
    mrs x9, mpidr_el1
    and x0, x9, #0xff
    ret
.size sched_cpu_id, . - sched_cpu_id

// sched_set_online_mask(x0 = mask) — publish CPUs available for scheduling.
// Called by smp_init once secondaries have reported online.
.global sched_set_online_mask
.type sched_set_online_mask, @function
sched_set_online_mask:
    adrp x9, g_cpu_online_mask
    add x9, x9, :lo12:g_cpu_online_mask
    cbnz x0, 1f
    mov x0, #1
1:
    str x0, [x9]
    ret
.size sched_set_online_mask, . - sched_set_online_mask

// sched_pick_cpu_mask(x0 = allowed mask) -> x0 = least-loaded allowed CPU.
// Uses only x9-x15 (preserves x1 and callee-saved regs).
.type sched_pick_cpu_mask, @function
sched_pick_cpu_mask:
    mov x8, x0                       // allowed mask
    mov x12, #0                      // best cpu
    mov x13, #-1                     // best load
    mov x14, #0                      // candidate cpu
spcm_cpu:
    cmp x14, #8
    b.hs spcm_done
    mov x15, #1
    lsl x15, x15, x14
    tst x8, x15
    b.eq spcm_next
    // count READY/RUNNING tasks assigned to x14
    mov x9, #0                       // load
    mov x10, #1                      // task id
spcm_task:
    cmp x10, #MAX_TASKS
    b.hs spcm_have_load
    adrp x11, g_tcb_array
    add x11, x11, :lo12:g_tcb_array
    mov x15, #TCB_SIZE
    mul x15, x10, x15
    add x11, x11, x15
    ldr w15, [x11, #TCB_STATE]
    cmp w15, #ST_READY
    b.eq spcm_count
    cmp w15, #ST_RUNNING
    b.ne spcm_tnext
spcm_count:
    adrp x11, g_task_cpu
    add x11, x11, :lo12:g_task_cpu
    ldr x15, [x11, x10, lsl #3]
    cmp x15, x14
    b.ne spcm_tnext
    add x9, x9, #1
spcm_tnext:
    add x10, x10, #1
    b spcm_task
spcm_have_load:
    cmp x9, x13
    b.hs spcm_next
    mov x13, x9
    mov x12, x14
spcm_next:
    add x14, x14, #1
    b spcm_cpu
spcm_done:
    mov x0, x12
    ret
.size sched_pick_cpu_mask, . - sched_pick_cpu_mask

// sched_init_task_meta(x0 = task id) — set default affinity (online mask)
// and least-loaded assigned CPU. Preserves x1; clobbers x9-x15 only.
.global sched_init_task_meta
.type sched_init_task_meta, @function
sched_init_task_meta:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cmp x0, #MAX_TASKS
    b.hs simm_ret
    mov x3, x0                       // task id (preserved across helper)
    adrp x9, g_cpu_online_mask
    add x9, x9, :lo12:g_cpu_online_mask
    ldr x4, [x9]
    cbnz x4, 1f
    mov x4, #1
1:
    adrp x9, g_task_affinity
    add x9, x9, :lo12:g_task_affinity
    str x4, [x9, x3, lsl #3]
    mov x0, x4
    bl sched_pick_cpu_mask           // preserves x1 (TCB base) and x3

    adrp x9, g_task_cpu
    add x9, x9, :lo12:g_task_cpu
    str x0, [x9, x3, lsl #3]
    mov x0, x3                       // return task id, not assigned CPU
simm_ret:
    ldp x29, x30, [sp], #16
    ret
.size sched_init_task_meta, . - sched_init_task_meta

// sched_set_affinity(x0 = task id, x1 = cpu mask) — update affinity hint.
// Constrains mask to online CPUs; if the task is not running and its
// assigned CPU is disallowed, reassign it to the lowest allowed CPU.
.global sched_set_affinity
.type sched_set_affinity, @function
sched_set_affinity:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    cbz x19, ssa_done
    cmp x19, #MAX_TASKS
    b.hs ssa_done

    adrp x9, g_cpu_online_mask
    add x9, x9, :lo12:g_cpu_online_mask
    ldr x10, [x9]
    cbz x10, 1f
    and x20, x20, x10
    cbnz x20, 1f
    mov x20, x10
1:

    mrs x21, daif
    msr daifset, #2
    adrp x9, g_sched_lock
    add x9, x9, :lo12:g_sched_lock
    mov w11, #1
2:
    ldaxr w10, [x9]
    cbnz w10, 2b
    stxr w12, w11, [x9]
    cbnz w12, 2b

    adrp x9, g_task_affinity
    add x9, x9, :lo12:g_task_affinity
    str x20, [x9, x19, lsl #3]

    // If the task is not RUNNING and its assigned CPU is not allowed, move
    // it to the lowest allowed CPU.
    adrp x9, g_tcb_array
    add x9, x9, :lo12:g_tcb_array
    mov x10, #TCB_SIZE
    mul x10, x19, x10
    add x9, x9, x10
    ldr w10, [x9, #TCB_STATE]
    cmp w10, #ST_RUNNING
    b.eq ssa_unlock

    adrp x9, g_task_cpu
    add x9, x9, :lo12:g_task_cpu
    ldr x10, [x9, x19, lsl #3]
    mov x11, #1
    lsl x11, x11, x10
    tst x11, x20
    b.ne ssa_unlock
    // lowest set bit of mask
    rbit x11, x20
    clz x11, x11
    str x11, [x9, x19, lsl #3]

ssa_unlock:
    adrp x9, g_sched_lock
    add x9, x9, :lo12:g_sched_lock
    stlr wzr, [x9]
    msr daif, x21
ssa_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size sched_set_affinity, . - sched_set_affinity

// sched_pin_cpu(x0 = task id, x1 = preferred cpu) — affinity hint helper.
// Pins to that CPU when it is online; otherwise leaves the task unpinned
// (online mask) so single-core boots still run it.
.global sched_pin_cpu
.type sched_pin_cpu, @function
sched_pin_cpu:
    adrp x9, g_cpu_online_mask
    add x9, x9, :lo12:g_cpu_online_mask
    ldr x10, [x9]
    mov x11, #1
    lsl x11, x11, x1
    tst x10, x11
    b.eq 1f
    mov x1, x11
    b sched_set_affinity
1:
    mov x1, x10
    b sched_set_affinity
.size sched_pin_cpu, . - sched_pin_cpu

// sched_pick_locked(x0 = cpu, x1 = current id) -> x0 = next task id or 0,
//                                            x1 = next TCB base.
// Highest fixed priority wins; scan order gives round-robin on ties. The
// current task is included last so a high-priority task cannot yield to a
// lower-priority task merely because its quantum ended.
// Scheduler lock must be held. Clobbers x0-x15; preserves x16-x30.
.type sched_pick_locked, @function
sched_pick_locked:
    mov x8, x0                       // cpu
    mov x9, x1                       // current id
    mov x10, #1                      // candidate distance from current
    mov x11, #0                      // selected task id
    mov x14, #0                      // selected priority
spl_prio_scan:
    cmp x10, #(MAX_TASKS + 1)        // include current at the end
    b.hs spl_prio_done
    add x12, x9, x10
    and x12, x12, #7
    mov x13, #TCB_SIZE
    mul x13, x12, x13
    adrp x15, g_tcb_array
    add x15, x15, :lo12:g_tcb_array
    add x15, x15, x13                // candidate TCB base
    ldr w13, [x15, #TCB_STATE]
    cmp w13, #ST_READY
    b.ne spl_prio_next
    adrp x13, g_task_affinity
    add x13, x13, :lo12:g_task_affinity
    ldr x13, [x13, x12, lsl #3]
    mov x15, #1
    lsl x15, x15, x8
    tst x13, x15
    b.eq spl_prio_next
    adrp x13, g_tele_task_prio
    add x13, x13, :lo12:g_tele_task_prio
    ldr x13, [x13, x12, lsl #3]
    cbz x11, spl_prio_choose
    cmp x13, x14
    b.ls spl_prio_next              // preserve scan order for equal prio
spl_prio_choose:
    mov x11, x12
    mov x14, x13
spl_prio_next:
    add x10, x10, #1
    b spl_prio_scan
spl_prio_done:
    cbz x11, spl_none
    // If the selected READY task was assigned elsewhere but permits this CPU,
    // migrate it while the scheduler lock is held.
    adrp x13, g_task_cpu
    add x13, x13, :lo12:g_task_cpu
    ldr x14, [x13, x11, lsl #3]
    cmp x14, x8
    b.eq 1f
    str x8, [x13, x11, lsl #3]
1:  mov x13, #TCB_SIZE
    mul x13, x11, x13
    adrp x15, g_tcb_array
    add x15, x15, :lo12:g_tcb_array
    add x15, x15, x13
    mov x0, x11
    mov x1, x15
    ret
spl_none:
    mov x0, #0
    mov x1, #0
    ret
.size sched_pick_locked, . - sched_pick_locked

// sched_enter_next_task() — called (bl) by a secondary CPU's idle loop.
// Saves the idle loop context into its per-CPU idle TCB; if a READY task is
// available it switches into it (returning later when the task yields back).
// If no task is ready it returns immediately to the caller (which wfi's).
.global sched_enter_next_task
.type sched_enter_next_task, @function
sched_enter_next_task:
    mrs x9, mpidr_el1
    and x9, x9, #0xff                // cpu
    mov x10, #TCB_SIZE
    mul x10, x9, x10
    adrp x17, g_idle_tcb
    add x17, x17, :lo12:g_idle_tcb
    add x17, x17, x10                // x17 = idle TCB base (scratch, preserved by pick)
    // Save idle loop context (x19-x28, x29, x30, sp) before clobbering.
    stp x19, x20, [x17, #TCB_X19]
    stp x21, x22, [x17, #TCB_X19 + 16]
    stp x23, x24, [x17, #TCB_X19 + 32]
    stp x25, x26, [x17, #TCB_X19 + 48]
    stp x27, x28, [x17, #TCB_X19 + 64]
    str x29, [x17, #TCB_X29]
    str x30, [x17, #TCB_X30]
    mov x10, sp
    str x10, [x17, #TCB_SP]

    mov x21, x9                      // x21 = cpu id (preserved by pick)
    mrs x19, daif
    msr daifset, #2
    adrp x9, g_sched_lock
    add x9, x9, :lo12:g_sched_lock
    mov w11, #1
1:
    ldaxr w10, [x9]
    cbnz w10, 1b
    stxr w12, w11, [x9]
    cbnz w12, 1b

    mov x0, x21
    mov x1, #0
    bl sched_pick_locked             // preserves x19-x28 (incl. x24 base)
    mov x23, x0                      // next id
    mov x22, x1                      // next base
    cbz x23, sen_no_task

    mov w9, #ST_RUNNING
    str w9, [x22, #TCB_STATE]
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    str x23, [x9, x21, lsl #3]

    adrp x9, g_sched_lock
    add x9, x9, :lo12:g_sched_lock
    stlr wzr, [x9]

    // Restore task context from x22 (forked from task_yield restore).
    mov x9, x22
    ldp x19, x20, [x9, #TCB_X19]
    ldp x21, x22, [x9, #TCB_X19 + 16]
    ldp x23, x24, [x9, #TCB_X19 + 32]
    ldp x25, x26, [x9, #TCB_X19 + 48]
    ldp x27, x28, [x9, #TCB_X19 + 64]
    ldr x29, [x9, #TCB_X29]
    ldr x30, [x9, #TCB_X30]
    ldr x10, [x9, #TCB_SP]
    mov sp, x10
    ldr x10, [x9, #TCB_ELR]
    msr elr_el1, x10
    ldr x10, [x9, #TCB_SPSR]
    msr spsr_el1, x10
    ldr x10, [x9, #TCB_TTBR0]
    mrs x11, ttbr0_el1
    cmp x10, x11
    b.eq 5f
    dsb ishst
    msr ttbr0_el1, x10
    isb
    tlbi vmalle1is
    dsb ish
    isb
5:
    ldr x10, [x9, #TCB_TPIDR]
    msr tpidr_el0, x10
    RESTORE_NEON x9
    ldr w10, [x9, #TCB_TASK_ID]
    adrp x11, g_task_saved_daif
    add x11, x11, :lo12:g_task_saved_daif
    ldr x10, [x11, x10, lsl #3]
    msr daif, x10
    ret

sen_no_task:
    adrp x9, g_sched_lock
    add x9, x9, :lo12:g_sched_lock
    stlr wzr, [x9]
    msr daif, x19
    // Reload idle registers (x17 holds idle TCB base) and return to loop.
    ldp x19, x20, [x17, #TCB_X19]
    ldp x21, x22, [x17, #TCB_X19 + 16]
    ldp x23, x24, [x17, #TCB_X19 + 32]
    ldp x25, x26, [x17, #TCB_X19 + 48]
    ldp x27, x28, [x17, #TCB_X19 + 64]
    ldr x29, [x17, #TCB_X29]
    ldr x30, [x17, #TCB_X30]
    ldr x10, [x17, #TCB_SP]
    mov sp, x10
    ret
.size sched_enter_next_task, . - sched_enter_next_task

// sched_cpu_idle_loop — secondary CPU scheduler loop (CPU c > 0).
// Runs on the secondary's boot stack with IRQs enabled. When no task is
// ready it parks in wfi (woken by timer ticks or the resched IPI).
.global sched_cpu_idle_loop
.type sched_cpu_idle_loop, @function
sched_cpu_idle_loop:
    bl sched_enter_next_task
    wfi
    b sched_cpu_idle_loop
.size sched_cpu_idle_loop, . - sched_cpu_idle_loop

// sched_cpu_setup(x0 = cpu) — initialise per-CPU scheduler state before a
// secondary enters sched_cpu_idle_loop. Clobbers x9-x10.
.global sched_cpu_setup
.type sched_cpu_setup, @function
sched_cpu_setup:
    cmp x0, #8
    b.hs 1f
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    str xzr, [x9, x0, lsl #3]
    adrp x9, g_percpu_need_resched
    add x9, x9, :lo12:g_percpu_need_resched
    str xzr, [x9, x0, lsl #3]
1:
    ret
.size sched_cpu_setup, . - sched_cpu_setup

// sched_kick_cpu(x0 = cpu) — send a reschedule IPI (SGI 0) to wake a core.
.global sched_kick_cpu
.type sched_kick_cpu, @function
sched_kick_cpu:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cmp x0, #8
    b.hs 1f
    mov x1, #0
    bl gic_send_ipi
1:
    ldp x29, x30, [sp], #16
    ret
.size sched_kick_cpu, . - sched_kick_cpu

.section .rodata
msg_task_hdr:
    .asciz "Tasks (id state prio cpu sp top used):\r\n"
msg_prio:
    .asciz " prio="
msg_cpu:
    .asciz " cpu="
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
