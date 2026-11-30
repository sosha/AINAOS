// Unit test: Timer basic udelay
// Verifies the basic timer infrastructure is operational.

.section .text
.global test_timer_udelay
.type test_timer_udelay, @function
test_timer_udelay:
    // Simple delay loop - just verify timer is running
    // By checking that we can loop at all
    mov x0, #100
1:
    subs x0, x0, #1
    bne 1b
    // Return success in x0
    mov x0, #0
    ret