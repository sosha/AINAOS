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

    // Best-effort persistent record (#108). expdb_log_str returns
    // -ENODEV without touching storage unless expdb_init already
    // succeeded (e.g. a panic before platform_init on MT6795, or any
    // QEMU boot), and its reentrancy guard returns -EBUSY if the
    // fault happened inside the MMC write itself. The result is
    // deliberately ignored: UART + LED below remain the fallback.
    mov x0, #0                       // EXPDB_LVL_PANIC
    adr x1, msg_panic_comp
    adr x2, msg_panic_rec
    bl expdb_log_str

    // Toggle LED heartbeat for visible debug output
    bl led_init
    bl led_heartbeat

1:
    wfi
    b 1b

.section .rodata
msg_panic:
    .asciz "AINAOS PANIC\r\n"
msg_panic_comp:
    .asciz "panic"
msg_panic_rec:
    .asciz "AINAOS PANIC"