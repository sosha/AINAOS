// boot/start.S — AINAOS stage-1 entry point (AArch64, bare metal)
// Linked at 0x40080000 by boot/linker.ld.

    .section .text.boot
    .align 4
    .global _start
    .type _start, @function
_start:
    // Stack: grow down from a private 4 KiB stack.
    adr x1, __stack_top
    mov sp, x1

    // Zero .bss. The linker marks it NOLOAD, so the loader may leave it
    // uninitialized (LK does on hardware). Do this before any .bss use.
    adrp x1, __bss_start
    add x1, x1, :lo12:__bss_start
    adrp x2, __bss_end
    add x2, x2, :lo12:__bss_end
bss_zero_loop:
    cmp x1, x2
    b.hs bss_zero_done
    str xzr, [x1], #8
    b bss_zero_loop
bss_zero_done:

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

    // Initialize UART: QEMU PL011 at 0x09000000, MT6795 UART0 at 0x11002000.
#ifdef UART_QEMU
    movz x0, #0x0900, lsl #16
#else
    movz x0, #0x1100, lsl #16   // 0x11000000
    movk x0, #0x2000            // 0x11002000
#endif
    bl uart_set_base
    mov x1, #1
    bl uart_init

    // Announce ourselves immediately so we see output even if later init hangs.
    adr x0, msg_boot
    bl uart_puts

    // Banner.
    adr x0, msg_v01
    bl uart_puts

.section .rodata
msg_boot:
    .asciz "AINAOS boot/start.S v0.1 — entry OK\r\n"
msg_v01:
    .asciz "AINAOS v0.1\r\n"

.section .bss
.align 12
__stack_top:
    .space 4096   // 4 KiB stack
g_mpidr:
    .zero 8