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

// pwm_blank() — duty to zero + commit. No-op if already blank.
.global pwm_blank
.type pwm_blank, @function
pwm_blank:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    adrp x9, g_pwm_blank
    add x9, x9, :lo12:g_pwm_blank
    ldr x9, [x9]
    cbnz x9, pwm_blank_done
    mov x0, #0x14
    bl pwm_rd
    mov x19, x0
    movz x9, #0x1FFF, lsl #16        // duty mask 0x1FFF0000
    bic x19, x19, x9                 // duty := 0, keep period bits
    mov x0, #0x14
    mov x1, x19
    bl pwm_wr
    bl pwm_commit
    adr x0, msg_pk_blank             // TEMP diagnostic
    mov x1, #1
    bl tp_log_hex
    adrp x9, g_pwm_blank
    add x9, x9, :lo12:g_pwm_blank
    mov x10, #1
    str x10, [x9]
pwm_blank_done:
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// pwm_unblank() — restore saved duty + commit. No-op if not blank.
.global pwm_unblank
.type pwm_unblank, @function
pwm_unblank:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    adrp x9, g_pwm_blank
    add x9, x9, :lo12:g_pwm_blank
    ldr x9, [x9]
    cbz x9, pwm_unblank_done
    mov x0, #0x14
    bl pwm_rd
    mov x19, x0
    adrp x9, g_pwm_saved_duty
    add x9, x9, :lo12:g_pwm_saved_duty
    ldr x20, [x9]
    movz x9, #0x1FFF, lsl #16        // duty mask 0x1FFF0000
    bic x19, x19, x9
    orr x19, x19, x20                // restore saved duty
    mov x0, #0x14
    mov x1, x19
    bl pwm_wr
    bl pwm_commit
    adr x0, msg_pk_blank             // TEMP diagnostic
    mov x1, xzr
    bl tp_log_hex
    adrp x9, g_pwm_blank
    add x9, x9, :lo12:g_pwm_blank
    str xzr, [x9]
pwm_unblank_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_pwm_duty: .asciz "PWMDUTY="
msg_pk_blank: .asciz "PKBLANK="
