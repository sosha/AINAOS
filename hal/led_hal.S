// hal/led_hal.S - LED heartbeat debug channel (Phase 1 "Hello silicon").
//
// The MT6795 LED is driven through the GPIO controller at 0x10005000. That
// address is not mapped on QEMU virt, so until a platform guard exists this
// driver only maintains a software state flag. led_toggle is the single place
// that will write the GPIO data register on hardware.
//
// Every function here is non-blocking: the boot path calls led_heartbeat with
// bl, so it must return. Periodic blinking belongs in the timer IRQ.

.section .bss
.align 8
.global g_led_state
g_led_state:
    .zero 8

.section .text
.align 4

// led_init - record the GPIO base and start with the LED off.
// Call once at boot. Returns.
.global led_init
.type led_init, @function
led_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Clear the software state.
    adrp x0, g_led_state
    add x0, x0, :lo12:g_led_state
    str xzr, [x0]

    ldp x29, x30, [sp], #16
    ret

// led_toggle - flip the LED state.
// Hardware: write the GPIO data register at 0x10005000. Not done yet because
// the address is unmapped under QEMU and the pin/mux values are unconfirmed.
.global led_toggle
.type led_toggle, @function
led_toggle:
    adrp x0, g_led_state
    add x0, x0, :lo12:g_led_state
    ldr x1, [x0]
    eor x1, x1, #1
    str x1, [x0]
    ret

// led_heartbeat - one short visible pulse, then return.
// Bounded busy-wait, so it cannot stall the boot flow.
.global led_heartbeat
.type led_heartbeat, @function
led_heartbeat:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    movz x0, #0x0D40
    movk x0, #0x0003, lsl #16         // 200,000 cycles
1:
    subs x0, x0, #1
    bne 1b

    bl led_toggle

    ldp x29, x30, [sp], #16
    ret
