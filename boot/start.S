// boot/start.S — AINAOS stage-1 entry point (AArch64, bare metal)
// Linked at 0x40080000 by boot/linker.ld.
//
//    aarch64-linux-gnu-as -o build/start.o boot/start.S
//    aarch64-linux-gnu-ld -T boot/linker.ld -o build/ainnakos.elf build/start.o
//
// Runs under QEMU:
//    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
//        -nographic -nic none -kernel build/ainnakos.elf
//
// The QEMU virt PL011 UART data register is at 0x09000000.

.section .text
.align 4
.global _start
.global uart_puts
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
    adrp x1, __vectors_start
    add x1, x1, :lo12:__vectors_start
    msr vbar_el1, x1
    b 2f
1:
    adrp x1, __vectors_start
    add x1, x1, :lo12:__vectors_start
    msr vbar_el2, x1
2:

    // Mask all exceptions while we bring up the basics.
    msr daifset, #0xf

    // Clear UART output then announce ourselves.
    adr x0, msg_boot
    bl uart_puts

1:
    wfi
    b 1b

// uart_puts — print NUL-terminated string from x0 on PL011 UART.
// Clobbers x0..x2, x9.
//    x0 -> string
//    x9 = UART data register address
.align 2
.type uart_puts, @function
uart_puts:
    mov x9, #0x09000000
1:
    ldrb w2, [x0], #1
    cbz w2, 2f
    strb w2, [x9]
    b 1b
2:
    ret

.section .rodata
.align 3
msg_boot:
    .asciz "AINAOS boot/start.S v0.1 — entry OK\r\n"

.section .bss
.align 12
__stack_space:
    .skip 4096
__stack_top:


