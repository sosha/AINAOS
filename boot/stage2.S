// boot/stage2.S — Minimal stage-2 payload loaded from cache partition.
// Self-contained: uses its own UART globals and stack. Assumes stage-1
// initialised MMU/GIC/timer before jumping here.

    .text
    .align 4
    .global stage2_entry
    .type stage2_entry, @function

stage2_entry:
    // Stack
    adr x1, __stage2_stack_top
    mov sp, x1

    // Write 'H', 'I' via UART (PL011 UARTDR at base+0)
    movz x2, #0x0900, lsl #16     // QEMU PL011 at 0x09000000
    mov w1, #0x48                 // 'H'
    strb w1, [x2, #0x00]
    mov w1, #0x49                 // 'I'
    strb w1, [x2, #0x00]

    // Loop forever
1:
    b 1b

__stage2_stack_top:
    .space 256
