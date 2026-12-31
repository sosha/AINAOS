// hal/pwm_hal.S — DISP_PWM0 backlight blank/unblank (#43 subset).
//
// The power button blanks via backlight duty, not panel power: LK
// leaves DISP_PWM0 enabled with a live duty level, so AINAOS inherits
// a running PWM and only has to drive the duty field to zero (blank)
// and restore it (unblank). Register map from the MTK BSP
// (ddp_pwm.c/ddp_reg.h, see reference/lineage-kernel):
//   DISP_PWM0_BASE 0x1401E000: EN +0x00 (bit0), COMMIT +0x08
//   (write 1 then 0 to latch), CON_0 +0x10 (clk div/threshold),
//   CON_1 +0x14 (bits[28:16] = duty level 0..1023, bits[9:0] = period).
//
// PWRKEY_HAL_TEST swaps the register block for g_pwm_fake_regs[]
// (seeded by pwm_init as LK would leave it) so tests/unit/
// test_pwrkey.sh can assert duty/commit writes on QEMU.

.section .bss
.balign 8
g_pwm_saved_duty: .skip 8            // CON_1 duty field (bits[28:16]) at init
g_pwm_blank:      .skip 8            // 1 while blanked
#ifdef PWRKEY_HAL_TEST
g_pwm_fake_regs:  .skip 32           // 8 words, indexed by byte offset
.global g_pwm_fake_writes
g_pwm_fake_writes:
    .skip 1024                       // 128 {offset,value} u32 write pairs
.global g_pwm_fake_write_count
g_pwm_fake_write_count:
    .skip 8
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
    movk x9, #0x1401, lsl #16        // 0x1401E000 DISP_PWM0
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
    mov x12, x0
    mov x13, x1
    adrp x9, g_pwm_fake_write_count
    add x9, x9, :lo12:g_pwm_fake_write_count
    ldr x10, [x9]
    cmp x10, #128
    b.hs 1f
    adrp x11, g_pwm_fake_writes
    add x11, x11, :lo12:g_pwm_fake_writes
    add x11, x11, x10, lsl #3
    str w12, [x11]
    str w13, [x11, #4]
    add x10, x10, #1
    str x10, [x9]
1:
    ret
#else
    movz x9, #0xE000
    movk x9, #0x1401, lsl #16        // 0x1401E000 DISP_PWM0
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
    // Preserve the latest nonzero level for power-key unblank.
    cbz x19, 1f
    lsl x10, x19, #16
    adrp x9, g_pwm_saved_duty
    add x9, x9, :lo12:g_pwm_saved_duty
    str x10, [x9]
1:
#ifdef PLATFORM_MT6795
    // This S6E3HA0 panel uses DCS brightness; DISP_PWM0 is kept in sync
    // as a fallback for boards whose backlight is PWM driven.
    mov x0, x19
    mov x9, #255
    mul x0, x0, x9
    mov x9, #1023
    udiv x0, x0, x9
    bl s6e3ha0_set_brightness
#endif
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
