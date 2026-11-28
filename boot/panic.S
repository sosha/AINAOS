// boot/panic.S — PANIC handler used by all exception vectors.
//
// Prints a message over the QEMU PL011 UART (0x09000000) and halts.
// Called from vectors.S when any exception occurs.

.section .text
.global panic
.type panic, @function
panic:
    adr x0, msg_panic
    bl uart_puts
1:
    wfi
    b 1b

.section .rodata
msg_panic:
    .asciz "AINAOS PANIC\r\n"
