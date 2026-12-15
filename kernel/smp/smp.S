// kernel/smp/smp.S — SMP secondary-core bring-up (issue #25 [P2-06]).
//
// Method: PSCI CPU_ON. The QEMU virt DTB advertises
//
//     psci {
//         method = "hvc";
//         cpu_on = <0xc4000003>;   // 64-bit PSCI 0.2+
//     };
//
// while the phone's stock DTB advertises `method = "smc"` and
// `cpu_on = 0x84000003` (PLAN.md §2.5). The conduit is therefore selected at
// build time instead of being guessed at runtime.
//
// CPU_ON(target_cpu, entry_point, context):
//   x0 = function id, x1 = target affinity, x2 = entry, x3 = context
//
// A secondary enters at `entry_point` with the MMU and caches off and the
// context value in x0. We pass that core's private stack top as the context,
// set sp before touching memory, install the vector table, and reuse the page
// tables core 0 already built (mmu_enable). It then reports its MPIDR and
// parks in wfi.
//
// Cores that firmware instead starts at the reset vector alongside the
// boot CPU (QEMU virt,secure=on — issue #146) never see CPU_ON: they
// park at _start on g_smp_release and join this same path via
// secondary_reset_entry once smp_init sets their flag (phase A).
//
// The scheduler is still single-core (P2-05), so secondaries never run tasks:
// parking keeps them from touching the TCB array until per-core run queues and
// spinlocks exist. Starting them only proves CPU_ON works and that a secondary
// can reach shared MMIO, which is exactly the #25 acceptance criterion.

.equ MAX_CPUS,             8
.equ SECONDARY_STACK_SIZE, 4096

// Reset-park release flags (#146): one word per CPU, set by smp_init
// for cores that firmware started at the reset vector and that are
// parked in _start (boot/start.S). In .data (not .bss) so the boot
// CPU's BSS zero loop cannot race a parked core's poll with garbage.
.section .data
.align 8
.global g_smp_release
g_smp_release:
    .zero MAX_CPUS * 8

.section .bss
.align 12
// One 4 KiB stack per possible CPU. Indexed by aff0; CPU 0 uses the boot stack
// in boot/start.S, but the slot is kept so the arithmetic is uniform.
.global secondary_stacks
secondary_stacks:
    .skip SECONDARY_STACK_SIZE * MAX_CPUS

.align 8
.global g_smp_started
g_smp_started:
    .zero 8

.align 8
.global g_smp_online
g_smp_online:
    .zero 8

.align 8
.global g_smp_cpu_online
g_smp_cpu_online:
    .zero MAX_CPUS * 8               // per-CPU arrival flags (aff0-indexed)

.align 4
// Serialises the multi-line CPU_ON report. Secondaries all write the same
// PL011 FIFO; without this, two lines interleave character by character.
g_smp_console_lock:
    .zero 4

.section .text
.align 4

// ------------------------------------------------------------
// smp_init() — send CPU_ON to every other possible CPU.
// Returns after the started cores have reported (bounded wait) or after
// ~500 ms. A refused CPU_ON is not an error: it means that CPU is absent or
// already running, which is the normal single-core case.
// ------------------------------------------------------------
.global smp_init
.type smp_init, @function
smp_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    // aff0 is the logical CPU number on QEMU virt (and on the MT6795 cluster).
    mrs x23, mpidr_el1
    and x23, x23, #0xff              // x23 = boot CPU

    mov x19, #1                      // x19 = candidate CPU
    mov x20, #0                      // x20 = successfully started

    // Phase A (#146): release cores that reset-started and are parked
    // at _start (QEMU virt,secure=on starts every core; the PSCI
    // conduit there is SMC@EL3, so CPU_ON via HVC is not an option for
    // them). Cores held off by firmware ignore the flags and are
    // CPU_ON'd in phase B below. Bounded 200 ms wait for reports.
    adrp x21, g_smp_release
    add x21, x21, :lo12:g_smp_release
    mov x22, #1
1:
    mov x9, #1
    str x9, [x21, x22, lsl #3]
    add x22, x22, #1
    cmp x22, #MAX_CPUS
    b.lo 1b
    dsb ish
    adrp x21, g_smp_online
    add x21, x21, :lo12:g_smp_online
    mov x22, #0
2:
    ldr x9, [x21]
    cmp x9, #(MAX_CPUS - 1)
    b.hs 3f
    cmp x22, #200
    b.hs 3f
    mov x0, #10
    bl udelay                        // 10 ms
    add x22, x22, #10
    b 2b
3:
    ldr x20, [x21]                   // x20 = cores online from phase A

1:
    cmp x19, #MAX_CPUS
    b.ge 2f
    cmp x19, x23
    b.eq 5f                          // never CPU_ON the boot CPU
    adrp x9, g_smp_cpu_online
    add x9, x9, :lo12:g_smp_cpu_online
    ldr x9, [x9, x19, lsl #3]
    cbnz x9, 5f                      // already online via phase A

    // stack_top = secondary_stacks + (cpu + 1) * SECONDARY_STACK_SIZE
    adrp x9, secondary_stacks
    add x9, x9, :lo12:secondary_stacks
    mov x10, #SECONDARY_STACK_SIZE
    add x11, x19, #1
    mul x10, x11, x10
    add x10, x9, x10                 // x10 = core's stack top

    movz x0, #0x0003                  // PSCI_CPU_ON, low half
#ifdef UART_MT6795
    movk x0, #0x8400, lsl #16         // 32-bit PSCI 0.1/0.2 (SMC)
#else
    movk x0, #0xc400, lsl #16         // 64-bit PSCI 0.2+ (HVC)
#endif
    mov x1, x19                      // target affinity (aff0)
    adrp x2, secondary_entry
    add x2, x2, :lo12:secondary_entry
    mov x3, x10                      // context = stack top
#ifdef UART_MT6795
    smc #0
#else
    hvc #0
#endif
    cbnz x0, 5f                      // non-zero: absent/already on, skip it
    add x20, x20, #1

5:
    add x19, x19, #1
    b 1b

2:
    adrp x9, g_smp_started
    add x9, x9, :lo12:g_smp_started
    str x20, [x9]

    // Wait for the secondaries to print and park BEFORE the boot CPU prints
    // its summary. Each bumps g_smp_online after its line, so waiting on the
    // count also orders the log. Bound the wait so a secondary that fails to
    // reach the park loop cannot hang boot.
    cbz x20, 3f
    adrp x21, g_smp_online
    add x21, x21, :lo12:g_smp_online
    mov x22, #0                      // elapsed ms
4:
    ldr x9, [x21]
    cmp x9, x20
    b.hs 3f
    cmp x22, #500
    b.hs 3f
    mov x0, #10
    bl udelay                        // 10 ms
    add x22, x22, #10
    b 4b

3:
    // Hold the same lock the secondaries use so the summary cannot interleave
    // with a late secondary line.
    bl smp_console_lock
    adr x0, msg_smp_started
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_smp_started_tail
    bl uart_puts

    cbz x20, 5f

    adrp x21, g_smp_online
    add x21, x21, :lo12:g_smp_online
    adr x0, msg_smp_online
    bl uart_puts
    ldr x0, [x21]
    bl uart_putdec
    adr x0, msg_smp_online_tail
    bl uart_puts
    b 6f

5:
    adr x0, msg_smp_none
    bl uart_puts
6:
    bl smp_console_unlock

smp_return:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.size smp_init, . - smp_init

// ------------------------------------------------------------
// smp_console_lock / smp_console_unlock — test-and-set spinlock for the
// shared UART. LDAXR/STXR give acquire/release ordering, which also makes the
// bytes before the unlock visible before a later lock holder writes.
// ------------------------------------------------------------
.type smp_console_lock, @function
smp_console_lock:
    adrp x9, g_smp_console_lock
    add x9, x9, :lo12:g_smp_console_lock
    mov w10, #1
1:
    ldaxr w11, [x9]
    cbnz w11, 1b
    stxr w12, w10, [x9]
    cbnz w12, 1b
    ret
.size smp_console_lock, . - smp_console_lock

.type smp_console_unlock, @function
smp_console_unlock:
    adrp x9, g_smp_console_lock
    add x9, x9, :lo12:g_smp_console_lock
    stlr wzr, [x9]
    ret
.size smp_console_unlock, . - smp_console_unlock

// ------------------------------------------------------------
// secondary_entry — first code a CPU_ON'd core runs.
// x0 = stack top passed as the PSCI context id.
// secondary_reset_entry — a reset-started core released from the
// _start park loop (#146): x10 = aff0, sp not yet valid. Both paths
// join at secondary_common with a private stack installed.
// ------------------------------------------------------------
.global secondary_reset_entry
.type secondary_reset_entry, @function
secondary_reset_entry:
    adrp x0, secondary_stacks
    add x0, x0, :lo12:secondary_stacks
    mov x1, #SECONDARY_STACK_SIZE
    add x2, x10, #1
    mul x1, x2, x1
    add x0, x0, x1                   // mirror smp_init's stack-top math
    mov sp, x0
    b secondary_common

.global secondary_entry
.type secondary_entry, @function
secondary_entry:
    mov sp, x0                       // private stack: safe before any memory use
secondary_common:
    msr daifset, #0xf                // secondaries do not take interrupts yet

    adrp x0, __vectors_start2
    add x0, x0, :lo12:__vectors_start2
    msr vbar_el1, x0
    mrs x0, cpacr_el1
    orr x0, x0, #(3 << 20)
    msr cpacr_el1, x0
    isb

    // Reuse core 0's level-1 table; only the translation registers are set.
    bl mmu_enable

    // Serialise the whole line: three cores share one UART FIFO.
    bl smp_console_lock

    mrs x19, mpidr_el1
    adr x0, msg_smp_cpu
    bl uart_puts
    and x0, x19, #0xff               // aff0: logical CPU number
    bl uart_putdec
    adr x0, msg_smp_mpidr
    bl uart_puts
    mov x0, x19
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts

    bl smp_console_unlock

    // Per-CPU arrival flag (phase-A/B accounting in smp_init).
    adrp x1, g_smp_cpu_online
    add x1, x1, :lo12:g_smp_cpu_online
    and x2, x19, #0xff
    mov x3, #1
    str x3, [x1, x2, lsl #3]

    // Publish arrival. LDXR/STXR avoids losing a count if two secondaries
    // report at the same time.
    adrp x1, g_smp_online
    add x1, x1, :lo12:g_smp_online
1:
    ldxr x2, [x1]
    add x2, x2, #1
    stxr w3, x2, [x1]
    cbnz w3, 1b

secondary_park:
    wfi
    b secondary_park

.size secondary_entry, . - secondary_entry

.section .rodata
msg_smp_started:
    .asciz "SMP: started "
msg_smp_started_tail:
    .asciz " secondary core(s)\r\n"
msg_smp_online:
    .asciz "SMP: online "
msg_smp_online_tail:
    .asciz "\r\n"
msg_smp_none:
    .asciz "SMP: no secondary cores (single-core boot)\r\n"
msg_smp_cpu:
    .asciz "SMP: cpu "
msg_smp_mpidr:
    .asciz " online mpidr=0x"
msg_crlf:
    .asciz "\r\n"
