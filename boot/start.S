// boot/start.S — AINAOS stage-1 entry point (AArch64, bare metal)
// Linked at 0x40080000 by boot/linker.ld.
//
// Runs under QEMU:
//    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
//        -nographic -nic none -kernel build/ainaos.elf
//
// UART driver in drivers/uart.S provides uart_set_base/uart_init/uart_putc/uart_puts/uart_puthex.
// QEMU virt PL011 UART base is 0x09000000.

.section .text
.align 4
.global _start
.type _start, @function
_start:
    // Stack: grow down from a private 4 KiB stack in .bss.
    adr x1, __stack_top
    mov sp, x1

    // Set exception vector base (VBAR_EL1/EL2) to the vector table at 0x40080000+0x800.
    mrs x0, CurrentEL
    lsr x0, x0, #2
    and x0, x0, #3
    cmp x0, #2
    b.eq 1f
    adrp x1, __vectors_start2
    add x1, x1, :lo12:__vectors_start2
    msr vbar_el1, x1
    b 2f

1:
    adrp x1, __vectors_start2
    add x1, x1, :lo12:__vectors_start2
    msr vbar_el2, x1

2:

    // Mask all exceptions while we bring up the basics.
    msr daifset, #0xf

    // Initialize UART: QEMU virt PL011 at 0x09000000.
    mov x0, #0x09000000
    bl uart_set_base
    mov x1, #1
    bl uart_init

    // Announce ourselves immediately so we see output even if later init hangs.
    adr x0, msg_boot
    bl uart_puts

    // Banner.
    adr x0, msg_v01
    bl uart_puts

    // Initialize MMU + caches (identity map 0x0-0x7FFFFFFF).
    bl mmu_init

    // Initialize GIC: QEMU virt GIC-400 at 0x08000000/0x08010000.
    mov x0, #0x08000000
    mov x1, #0x08010000
    bl gic_set_base
    bl gic_init

    // Initialize generic timer.
    bl timer_init

    // Timer self-test.
    bl timer_selftest

    // ---- Scheduler bring-up (issue #24) ----
    // Initialize the scheduler (main/idle = task 0).
    bl sched_init

    // Create task 1: prints "T1 " and yields, forever.
    adr x0, task1_entry
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #4096
    bl task_create

    // Create task 2: prints "T2 " and yields, forever.
    adr x0, task2_entry
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #8192
    bl task_create

    // Yield to task 1 so tasks 1 and 2 alternate.
    bl task_yield

    // Unmask IRQs so the generic timer (PPI 30) can preempt via the IRQ
    // handler, which calls task_yield to switch tasks. Keep Debug/Abort/FIQ
    // masked; only the IRQ bit is cleared.
    msr daifclr, #2

    // Park main: forever wfi. Main won't reschedule after yielding.
park_main:
    wfi
    b park_main

.section .rodata
msg_boot:
    .asciz "AINAOS boot/start.S v0.1 — entry OK\r\n"
msg_v01:
    .asciz "AINAOS v0.1\r\n"

.section .text
msg_t1:
    .asciz "T1 "

msg_t2:
    .asciz "T2 "

task1_entry:
1:
    adr x0, msg_t1
    bl uart_puts
    bl task_yield
    b 1b

task2_entry:
1:
    adr x0, msg_t2
    bl uart_puts
    bl task_yield
    b 1b

.section .bss
.align 12
__stack_space:
    .skip 4096
__stack_top: