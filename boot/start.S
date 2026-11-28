// boot/start.S — AINAOS stage-1 entry point (AArch64, bare metal)
// Linked at 0x40080000 by boot/linker.ld.
//
// Runs under QEMU:
//    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
//        -nographic -nic none -kernel build/ainnakos.elf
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

    // Initialize UART: QEMU virt PL011 at 0x09000000, divisor = 1 (placeholder).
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

    // Initialize GIC: QEMU virt GIC-400 at 0x08000000/0x08010000.
    // (MT6795: 0x10221000/0x10222000 — swap bases on real hardware.)
    mov x0, #0x08000000
    mov x1, #0x08010000
    bl gic_set_base
    bl gic_init

    // Initialize generic timer.
    bl timer_init

    // Timer self-test: verify udelay(1_000_000) ≈ 1 second using timer_uptime_ns.
    bl timer_selftest

    // Heartbeat: print a dot once per second (simple polling loop).
    // Each iteration sends one byte and waits 100ms via a timer interrupt.
    // For now we emit one heartbeat and then proceed to panic test.
    adr x0, msg_heartbeat
    bl uart_puts

    // Trigger panic test.
    bl panic

    wfi
    b 1b

.section .rodata
msg_boot:
    .asciz "AINAOS boot/start.S v0.1 — entry OK\r\n"

msg_v01:
    .asciz "AINAOS v0.1\r\n"

msg_heartbeat:
    .ascii "."

.section .bss
.align 12
__stack_space:
    .skip 4096
__stack_top:
