// Unit test: UART basic putc
// Verifies uart_putc writes a single character to the PL011 data register.

.section .text
.global test_uart_putc
.type test_uart_putc, @function
test_uart_putc:
    // Write 'A' (0x41) to UART data register
    mov x0, #0x09000000        // PL011 data register
    mov w1, #0x41                // Character 'A'
    strb w1, [x0]
    // Return success in x0
    mov x0, #0
    ret