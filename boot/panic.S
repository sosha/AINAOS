// boot/panic.S — PANIC handler used by all exception vectors.
//
// Prints a message over the QEMU PL011 UART (0x09000000) and also toggles
// the LED heartbeat for visible debug output. Panics cleanly on a forced
// exception, with both UART and LED feedback.
//
// Based on issue #28 CI gates and Phase 1 "Hello silicon" requirements.
.section .text
.global panic
.type panic, @function
panic:
    // Output panic message via UART
    adr x0, msg_panic
    bl uart_puts

    // Toggle LED heartbeat for visible debug output
    bl led_init
    bl led_heartbeat

1:
    wfi
    b 1b

.section .rodata
msg_panic:
    .asciz "AINAOS PANIC\r\n"