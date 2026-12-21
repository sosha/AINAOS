// hal/pwm_hal.S — DISP_PWM0 backlight blank/unblank (#43 subset).
//
// The power button blanks via backlight duty, not panel power: LK
// leaves DISP_PWM0 enabled with a live duty level, so AINAOS inherits
// a running PWM and only has to drive the duty field to zero (blank)
// and restore it (unblank). Register map from the MTK BSP
// (ddp_pwm.c/ddp_reg.h, see reference/lineage-kernel):
//   DISP_PWM0 physical base 0x1401E000 (mt6795.dtsi); the block is
//   accessed through the MMIO virtual alias 0xF401E000
//   (mt_reg_base.h: 0xF0000000 alias region), which is what the code
//   below uses and what hardware tests confirmed readable/writable.
//   EN +0x00 (bit0), COMMIT +0x08 (write 1 then 0 to latch),
//   CON_0 +0x10 (clk div/threshold),
//   CON_1 +0x14 (bits[28:16] = duty level 0..1023, bits[9:0] = period).
//
// Hardware note (2026-12 hw bring-up): PWM register writes behave
// correctly on-device (CON_1 duty/period latches read back as written,
// e.g. 0x038003FF -> 0x03FF03FF -> 0x000003FF), but the panel backlight
// does NOT change: the Samsung S6E3HA0 panel takes brightness via DSI
// commands (0x51/0x53/0x55 through lcm_setbacklight_cmdq), not via the
// DISP_PWM0 pin. See docs/hardware/s6e3ha0-init.md and
// docs/bringup-log.md. Real brightness control therefore needs a
// DSI/LCM backlight path, not PWM.
//
// PWRKEY_HAL_TEST swaps the register block for g_pwm_fake_regs[]
// (seeded by pwm_init as LK would leave it) so tests/unit/
// test_pwrkey.sh can assert duty/commit writes on QEMU.

.section .data
.balign 8
// Settings state: brightness level index 0..8 (8 = LK default, untouched)
// and volume 0..15. Both persisted values start at 8.
g_settings_bright: .quad 8
.global g_settings_bright
.type g_settings_bright, @object
g_settings_volume: .quad 8
.global g_settings_volume
.type g_settings_volume, @object

.section .bss
.balign 8
g_pwm_saved_duty: .skip 8            // CON_1 duty field (bits[28:16]) at init
g_pwm_blank:      .skip 8            // 1 while blanked
#ifdef PWRKEY_HAL_TEST
g_pwm_fake_regs:  .skip 32           // 8 words, indexed by byte offset
.global g_pwm_fake_regs
.type g_pwm_fake_regs, @object
#endif

.text

// pwm_rd(x0 = byte offset) -> x0 = reg value. Leaf.
.type pwm_rd, @function
pwm_rd:
#ifdef PWRKEY_HAL_TEST
    adrp x9, g_pwm_fake_regs
    add x9, x9, :lo12:g_pwm_fake_regs
    ldr w0, [x9, x0]
    ret
#else
    movz x9, #0xE000
    movk x9, #0xF401, lsl #16        // 0xF401E000 DISP_PWM0 (MT6795)
    ldr w0, [x9, x0]
    ret
#endif

// pwm_wr(x0 = byte offset, x1 = value). Leaf.
.type pwm_wr, @function
pwm_wr:
#ifdef PWRKEY_HAL_TEST
    adrp x9, g_pwm_fake_regs
    add x9, x9, :lo12:g_pwm_fake_regs
    str w1, [x9, x0]
    ret
#else
    movz x9, #0xE000
    movk x9, #0xF401, lsl #16        // 0xF401E000 DISP_PWM0 (MT6795)
    str w1, [x9, x0]
    ret
#endif

// pwm_commit() — pulse COMMIT (1 then 0) to latch CON updates.
.type pwm_commit, @function
pwm_commit:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #0x08
    mov x1, #1
    bl pwm_wr
    mov x0, #0x08
    mov x1, #0
    bl pwm_wr
    ldp x29, x30, [sp], #16
    ret

// pwm_init() — save the LK-programmed duty level; blank=0.
// In the test build, seed the fake block as LK would leave it
// (EN=1, duty=500, period=1023) so unblank has something to restore.
.global pwm_init
.type pwm_init, @function
pwm_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
#ifdef PWRKEY_HAL_TEST
    mov x0, #0x00
    mov x1, #1
    bl pwm_wr                        // EN = 1
    mov x0, #0x14
    movz x1, #0x03FF
    movk x1, #0x01F4, lsl #16        // CON_1 = (500<<16) | 1023
    bl pwm_wr
#endif
    mov x0, #0x14
    bl pwm_rd                        // CON_1
    movz x9, #0x1FFF, lsl #16        // duty mask 0x1FFF0000
    and x0, x0, x9
    adrp x1, g_pwm_saved_duty
    add x1, x1, :lo12:g_pwm_saved_duty
    str x0, [x1]
    mov x1, x0                       // TEMP diagnostic: LK duty at init
    adr x0, msg_pwm_duty
    bl tp_log_hex
    ldp x29, x30, [sp], #16
    ret

// pmic_pwrkey_init() — test-build PMIC init: EN + duty on fake block.
// Fake PMIC state: EN=1, duty=500, period=1023.
.global pmic_pwrkey_init
.type pmic_pwrkey_init, @function
pmic_pwrkey_init:
#if defined(PWRKEY_HAL_TEST)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #0x00
    mov x1, #1
    bl pwm_wr                        // EN = 1
    mov x0, #0x14
    movz x1, #0x03FF
    movk x1, #0x01F4, lsl #16        // CON_1 = (500<<16) | 1023
    bl pwm_wr
    ldp x29, x30, [sp], #16
#endif
    ret

// pmic_pwrkey_inject() — simulate a power-key press edge.
// Sets down flag; caller prints injected status. (PWRKEY_HAL_TEST only).
.global pmic_pwrkey_inject
.type pmic_pwrkey_inject, @function
pmic_pwrkey_inject:
#ifdef PWRKEY_HAL_TEST
    adrp x9, g_pwm_fake_regs
    add x9, x9, :lo12:g_pwm_fake_regs
    movz w10, #1
    str w10, [x9, #0x20]            // fake PMIC pressed flag @ offset 0x20
#endif
    ret

// pmic_pwrkey_release() — simulate a power-key release edge.
// Clears down flag; toggles backlight blank on press+release cycle.
.global pmic_pwrkey_release
.type pmic_pwrkey_release, @function
pmic_pwrkey_release:
#ifdef PWRKEY_HAL_TEST
    adrp x9, g_pwm_fake_regs
    add x9, x9, :lo12:g_pwm_fake_regs
    movz w10, #0
    str w10, [x9, #0x20]            // clear pressed flag
    // Toggle blank state like a real power button press/release.
    adrp x10, g_pwm_blank
    add x10, x10, :lo12:g_pwm_blank
    ldr w11, [x10]
    eor w11, w11, #1
    str w11, [x10]
    mov w0, w11
    mov w1, w11
    mov x0, #0x00
    bl pwm_wr
#endif
    ret

// pmic_pwrkey_poll_service() — one pass: consume latched press edge,
// toggling blank if a press was injected since the last poll.
// Returns nothing.
.global pmic_pwrkey_poll_service
.type pmic_pwrkey_poll_service, @function
pmic_pwrkey_poll_service:
#ifdef PWRKEY_HAL_TEST
    adrp x9, g_pwm_fake_regs
    add x9, x9, :lo12:g_pwm_fake_regs
    ldr w10, [x9, #0x20]
    cbz w10, 1f
    str wzr, [x9, #0x20]            // consume edge
    adrp x11, g_pwm_blank
    add x11, x11, :lo12:g_pwm_blank
    ldr w12, [x11]
    eor w12, w12, #1
    str w12, [x11]
    mov w0, w12
    mov w1, w12
    mov x0, #0x00
    bl pwm_wr
1:
#endif
    ret

// pmic_pwrkey_down() -> x0 = 1 while power key is pressed.
.global pmic_pwrkey_down
.type pmic_pwrkey_down, @function
pmic_pwrkey_down:
#ifdef PWRKEY_HAL_TEST
    adrp x0, g_pwm_fake_regs
    add x0, x0, :lo12:g_pwm_fake_regs
    ldr w0, [x0, #0x20]
    cmp w0, #0
    cset w0, ne
#else
    mov w0, #0
#endif
    ret


// pwm_is_blank() -> x0 = 1 while blanked.
.global pwm_is_blank
.type pwm_is_blank, @function
pwm_is_blank:
    adrp x0, g_pwm_blank
    add x0, x0, :lo12:g_pwm_blank
    ldr x0, [x0]
    ret

// pwm_set_level(w0 = level 0..1023) — stock disp_pwm_set_backlight
// sequence (#43): duty field, then EN bit (1 if level>0 else 0),
// then COMMIT pulse. Updates g_pwm_blank. Clamped to 0..1023.
.global pwm_set_level
.type pwm_set_level, @function
pwm_set_level:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov x19, x0
    mov x9, #1023
    cmp x19, x9
    csel x19, x19, x9, le
    cmp x19, #0
    csel x19, xzr, x19, lt
    // CON_1 duty field (bits[28:16]), keep period bits.
    mov x0, #0x14
    bl pwm_rd
    movz x9, #0x1FFF, lsl #16        // duty mask 0x1FFF0000
    bic x0, x0, x9
    mov x10, x19
    lsl x10, x10, #16
    orr x0, x0, x10
    mov x1, x0
    mov x0, #0x14
    bl pwm_wr
    // EN bit (reg 0x00 bit0): on iff level > 0.
    mov x0, #0x00
    bl pwm_rd
    cbnz x19, 1f
    bic x0, x0, #1
    b 2f
1:
    orr x0, x0, #1
2:
    mov x1, x0
    mov x0, #0x00
    bl pwm_wr
    bl pwm_commit
    adr x0, msg_pwm_duty             // #192: log applied duty (0..1023)
    mov x1, x19
    bl tp_log_hex
    cmp x19, #0
    cset x10, eq
    adrp x9, g_pwm_blank
    add x9, x9, :lo12:g_pwm_blank
    str x10, [x9]
    adr x0, msg_pk_blank             // TEMP diagnostic: 1=blank, 0=lit
    mov x1, x10
    bl tp_log_hex
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// pwm_blank() — duty to zero + EN off + commit (stock level 0).
.global pwm_blank
.type pwm_blank, @function
pwm_blank:
    mov w0, #0
    b pwm_set_level

// pwm_unblank() — restore the duty saved at pwm_init.
.global pwm_unblank
.type pwm_unblank, @function
pwm_unblank:
    adrp x9, g_pwm_saved_duty
    add x9, x9, :lo12:g_pwm_saved_duty
    ldr x9, [x9]
    lsr w0, w9, #16
    b pwm_set_level

.section .rodata
msg_pwm_duty: .asciz "PWMDUTY="
msg_pk_blank: .asciz "PKBLANK="
