// boot/stage2.S — Minimal stage-2 payload loaded from cache partition.
// Self-contained: writes 'H', 'I' via UART then loops forever.
// Entry is stage2_entry to avoid clashing with stage-1's _start.
stage2_entry:
    // Stack
    adr x1, __stage2_stack_top
    mov sp, x1

    // Write 'H', 'I' via UARTDR (base+0). QEMU PL011 at 0x09000000 by
    // default; build with -DUART_MT6795 (tools/stage2.py --mt6795) for
    // MT6795 UART0 at 0x11002000.
#ifdef UART_MT6795
    movz x2, #0x1100, lsl #16
    movk x2, #0x2000
#else
    movz x2, #0x0900, lsl #16     // QEMU PL011 at 0x09000000
#endif
    mov w1, #0x48                 // 'H'
    strb w1, [x2, #0x00]
    mov w1, #0x49                 // 'I'
    strb w1, [x2, #0x00]

    // Loop forever
1:
    b 1b

__stage2_stack_top:
    .space 256