// hal/led_hal.S — panic-code blink channel (#18).
//
// Stock board config (lcsh6795_lwt_l cust_leds.c) leaves the RGB
// notification LEDs at MT65XX_LED_MODE_NONE, so there is no usable
// notification-LED channel. The channel that IS wired and stock-
// supported is the vibrator motor, driven by the MT6331 PMIC LDO:
//   enable  DIGLDO_CON12 (0x0560) RG_VIBR_EN    bit10
//   voltage DIGLDO_CON20 (0x0570) RG_VIBR_VOSEL bits[6:4], stock = 5
//           (cust_vibrator.c vib_vol = 0x5, "2.8V for vibr")
// driven through PWRAP exactly like the VGP1 touch rail. The coded
// panic (boot/panic.S) toggles this channel in count pulses, so a
// failure is still diagnosable by feel when UART/display are dead.
//
// Platforms without the PMIC (QEMU) keep only the g_led_state flag.
// LED_HAL_TEST swaps the PMIC accessors for a fake register file
// whose CON12 writes are logged as an EN transition sequence, so
// tests/unit/test_led.sh can assert the exact blink pattern of
// led_toggle/led_set/led_heartbeat (`ledtest` shell command).

.equ VIBR_EN_REG,     0x0560          // MT6331 DIGLDO_CON12
.equ VIBR_EN_MASK,    0x0400          // RG_VIBR_EN bit10
.equ VIBR_VOSEL_REG,  0x0570          // MT6331 DIGLDO_CON20
.equ VIBR_VOSEL_MASK, 0x0070          // RG_VIBR_VOSEL bits[6:4]
.equ VIBR_VOSEL_2V8,  0x0050          // value 5 -> 2.8 V (stock)

.section .bss
.align 8
.global g_led_state
g_led_state:
    .zero 8                           // 1 while the channel is driven on
#ifdef LED_HAL_TEST
g_led_fake_regs:    .skip 16384       // fake PMIC regfile (adr>>1 & 0x1FFF)
g_led_fake_seq:     .skip 512         // EN bit of each CON12 write
g_led_fake_seq_len: .zero 8
#endif

.section .text
.align 4

// ---- PMIC accessors (charger_hal pmic_rd16/wr16 pattern) ----------------
.type led_pmic_rd16, @function
led_pmic_rd16:
#ifdef LED_HAL_TEST
    adrp x9, g_led_fake_regs
    add x9, x9, :lo12:g_led_fake_regs
    lsr x0, x0, #1
    and x0, x0, #0x1FFF
    ldrh w0, [x9, x0, lsl #1]
    ret
#elif defined(PLATFORM_MT6795)
    b pwrap_read16
#else
    mov x0, #-1
    ret
#endif

.type led_pmic_wr16, @function
led_pmic_wr16:
#ifdef LED_HAL_TEST
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    adrp x9, g_led_fake_regs
    add x9, x9, :lo12:g_led_fake_regs
    lsr x10, x19, #1
    and x10, x10, #0x1FFF
    strh w20, [x9, x10, lsl #1]
    movz x10, #VIBR_EN_REG
    cmp x19, x10
    b.ne 1f
    // log the EN transition for pattern assertions
    adrp x9, g_led_fake_seq_len
    add x9, x9, :lo12:g_led_fake_seq_len
    ldr x10, [x9]
    cmp x10, #512
    b.hs 1f
    adrp x11, g_led_fake_seq
    add x11, x11, :lo12:g_led_fake_seq
    tst w20, #VIBR_EN_MASK
    mov w12, #0
    b.eq 2f
    mov w12, #1
2:
    strb w12, [x11, x10]
    add x10, x10, #1
    str x10, [x9]
1:
    mov x0, #0
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#elif defined(PLATFORM_MT6795)
    b pwrap_write16
#else
    mov x0, #0
    ret
#endif

// led_rmw16(x0 = adr, x1 = mask, x2 = bits) — masked field update.
// A failed read (no PMIC / early boot) skips the write entirely.
.type led_rmw16, @function
led_rmw16:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl led_pmic_rd16
    cmn x0, #1
    b.eq led_rmw_done
    bic x0, x0, x20
    orr x0, x0, x21
    mov x1, x0
    mov x0, x19
    bl led_pmic_wr16
led_rmw_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// led_drive_on(x0 = 0/1) — write the vibrator EN bit from the flag.
// No-op on platforms without the PMIC (flag-only builds).
.type led_drive_on, @function
led_drive_on:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov x19, x0
    mov x0, #VIBR_EN_REG
    movz x1, #VIBR_EN_MASK
    cbz x19, 1f
    mov x2, x1
    b 2f
1:
    mov x2, #0
2:
    bl led_rmw16
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// led_init() — channel off, stock 2.8 V vibrator voltage selected.
// Order mirrors stock vibr_power_set + Enable/Disable_HW: VOSEL
// first, then EN=0. Safe to call from the panic path (masked IRQs;
// PWRAP polls are bounded and a dead PMIC just skips the writes).
.global led_init
.type led_init, @function
led_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x0, g_led_state
    add x0, x0, :lo12:g_led_state
    str xzr, [x0]
    mov x0, #VIBR_VOSEL_REG
    movz x1, #VIBR_VOSEL_MASK
    movz x2, #VIBR_VOSEL_2V8
    bl led_rmw16
    mov x0, #0
    bl led_drive_on
    ldp x29, x30, [sp], #16
    ret

// led_set(x0 = on) — drive the channel to the given state.
.global led_set
.type led_set, @function
led_set:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov x19, x0
    adrp x0, g_led_state
    add x0, x0, :lo12:g_led_state
    cmp x19, #0
    mov x10, #0
    b.eq 1f
    mov x10, #1
1:
    str x10, [x0]
    mov x0, x10
    bl led_drive_on
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// led_toggle() — flip the channel state (panic_blink primitive).
.global led_toggle
.type led_toggle, @function
led_toggle:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x0, g_led_state
    add x0, x0, :lo12:g_led_state
    ldr x1, [x0]
    eor x1, x1, #1
    str x1, [x0]
    mov x0, x1
    bl led_drive_on
    ldp x29, x30, [sp], #16
    ret

// led_heartbeat() — one bounded on/off pulse for boot bring-up.
// Must end OFF: the previous toggle-only version left the channel
// (now a real vibrator) driven forever after boot.
.global led_heartbeat
.type led_heartbeat, @function
led_heartbeat:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #1
    bl led_set
    movz x1, #0x0D40
    movk x1, #0x0003, lsl #16         // 200,000 cycles
1:
    subs x1, x1, #1
    b.ne 1b
    mov x0, #0
    bl led_set
    ldp x29, x30, [sp], #16
    ret

#ifdef LED_HAL_TEST
// led_fake_en() -> x0 = RG_VIBR_EN bit of fake CON12.
.type led_fake_en, @function
led_fake_en:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #VIBR_EN_REG
    bl led_pmic_rd16
    and x0, x0, #VIBR_EN_MASK
    lsr x0, x0, #10
    ldp x29, x30, [sp], #16
    ret

// led_fake_seq_clear() — reset the transition log between cases.
.type led_fake_seq_clear, @function
led_fake_seq_clear:
    adrp x9, g_led_fake_seq_len
    add x9, x9, :lo12:g_led_fake_seq_len
    str xzr, [x9]
    ret

// led_selftest() -> x0 = 0 pass, -1 fail. One line per case.
.global led_selftest
.type led_selftest, @function
led_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    // Case 1 (init): stock VOSEL=5 selected, EN=0, flag=0.
    adr x0, msg_led1
    bl uart_puts
    bl led_fake_seq_clear
    bl led_init
    mov x0, #VIBR_VOSEL_REG
    bl led_pmic_rd16
    and x0, x0, #VIBR_VOSEL_MASK
    cmp x0, #VIBR_VOSEL_2V8
    b.ne led_test_fail
    bl led_fake_en
    cbnz x0, led_test_fail
    adrp x9, g_led_state
    add x9, x9, :lo12:g_led_state
    ldr x9, [x9]
    cbnz x9, led_test_fail
    adr x0, msg_led_ok
    bl uart_puts

    // Case 2 (toggle): four toggles log EN = 1,0,1,0 and end off —
    // the exact pulse train panic_blink emits per blink.
    adr x0, msg_led2
    bl uart_puts
    bl led_fake_seq_clear
    bl led_toggle
    bl led_toggle
    bl led_toggle
    bl led_toggle
    adrp x19, g_led_fake_seq
    add x19, x19, :lo12:g_led_fake_seq
    adrp x9, g_led_fake_seq_len
    add x9, x9, :lo12:g_led_fake_seq_len
    ldr x9, [x9]
    cmp x9, #4
    b.ne led_test_fail
    ldrb w10, [x19]
    cmp w10, #1
    b.ne led_test_fail
    ldrb w10, [x19, #1]
    cbnz w10, led_test_fail
    ldrb w10, [x19, #2]
    cmp w10, #1
    b.ne led_test_fail
    ldrb w10, [x19, #3]
    cbnz w10, led_test_fail
    bl led_fake_en
    cbnz x0, led_test_fail
    adr x0, msg_led_ok
    bl uart_puts

    // Case 3 (set): explicit on/off drives EN both ways.
    adr x0, msg_led3
    bl uart_puts
    mov x0, #1
    bl led_set
    bl led_fake_en
    cmp x0, #1
    b.ne led_test_fail
    mov x0, #0
    bl led_set
    bl led_fake_en
    cbnz x0, led_test_fail
    adr x0, msg_led_ok
    bl uart_puts

    // Case 4 (heartbeat): one bounded pulse, ends off (boot path).
    adr x0, msg_led4
    bl uart_puts
    bl led_fake_seq_clear
    bl led_heartbeat
    adrp x19, g_led_fake_seq
    add x19, x19, :lo12:g_led_fake_seq
    adrp x9, g_led_fake_seq_len
    add x9, x9, :lo12:g_led_fake_seq_len
    ldr x9, [x9]
    cmp x9, #2
    b.ne led_test_fail
    ldrb w10, [x19]
    cmp w10, #1
    b.ne led_test_fail
    ldrb w10, [x19, #1]
    cbnz w10, led_test_fail
    adrp x9, g_led_state
    add x9, x9, :lo12:g_led_state
    ldr x9, [x9]
    cbnz x9, led_test_fail
    adr x0, msg_led_ok
    bl uart_puts

    mov x0, #0
    b led_test_ret
led_test_fail:
    adr x0, msg_led_fail
    bl uart_puts
    mov x0, #-1
led_test_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#endif // LED_HAL_TEST

.section .rodata
#ifdef LED_HAL_TEST
msg_led1: .asciz "ledtest: init ..."
msg_led2: .asciz "ledtest: toggle ..."
msg_led3: .asciz "ledtest: set ..."
msg_led4: .asciz "ledtest: heartbeat ..."
msg_led_ok: .asciz " ok\r\n"
msg_led_fail: .asciz " FAIL\r\n"
#endif
