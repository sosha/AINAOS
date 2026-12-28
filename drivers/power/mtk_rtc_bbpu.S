// drivers/power/mtk_rtc_bbpu.S — Decoupled MT6795 RTC BBPU power-off fallback (#371).
//
// Zero PLATFORM_* #ifdefs and zero hardcoded PMIC_WRAP MMIO: consumes pluggable
//   pmic_rd16(w0 = reg) -> w0 = val16
//   pmic_wr16(w0 = reg, w1 = val16)
// callbacks bound via mtk_rtc_bbpu_bind(rd_fn, wr_fn), so the exact same
// sequence is unit-tested in QEMU and bound to pwrap_* on MT6795 hardware.
//
// Register offsets match hal/reset_hal.S (stock hal_rtc_bbpu_pwdn):
//   0x8000 RTC_BBPU   (bit 6 = CBUSY, write 0x4309 = KEY|AUTO|PWREN, bit 2 clear)
//   0x802C RTC_PDN1   (bits 12:8 = RTC GPIO users)
//   0x8036 RTC_PROT   (unlock sequence: 0x586A then 0x9136)
//   0x803C RTC_WRTGR  (write 1 to commit register update)
//   0x803E RTC_CON    (bit 5 = F32KOB)

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ RTC_BBPU,           0x8000
.equ RTC_PDN1,           0x802C
.equ RTC_PROT,           0x8036
.equ RTC_WRTGR,          0x803C
.equ RTC_CON,            0x803E

.equ RTC_UNLOCK1,        0x586A
.equ RTC_UNLOCK2,        0x9136
.equ RTC_BBPU_PWDN,      0x4309
.equ RTC_BBPU_CBUSY,     0x0040
.equ RTC_PDN1_GPIO_MASK, 0x1F00
.equ RTC_CON_F32KOB,     0x0020
.equ RTC_POLL_ITERS,     0x10000

.section .bss
BSS_U64 g_rtc_pmic_rd16
BSS_U64 g_rtc_pmic_wr16

.section .text

// mtk_rtc_bbpu_bind(x0 = pmic_rd16_fn, x1 = pmic_wr16_fn)
FUNC_BEGIN mtk_rtc_bbpu_bind
    ADR_ABS x9, g_rtc_pmic_rd16
    str x0, [x9]
    ADR_ABS x9, g_rtc_pmic_wr16
    str x1, [x9]
    ret
FUNC_END mtk_rtc_bbpu_bind

.type rtc_bbpu_trigger, @function
rtc_bbpu_trigger:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!

    ADR_ABS x9, g_rtc_pmic_rd16
    ldr x19, [x9]
    ADR_ABS x9, g_rtc_pmic_wr16
    ldr x20, [x9]

    mov w0, #RTC_WRTGR
    mov w1, #1
    blr x20

    mov w21, #RTC_POLL_ITERS
1:
    mov w0, #RTC_BBPU
    blr x19
    tst w0, #RTC_BBPU_CBUSY
    b.eq 2f
    subs w21, w21, #1
    b.ne 1b
    mov w0, #EIO
    b 3f
2:
    mov w0, #E_OK
3:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// mtk_rtc_bbpu_poweroff() -> w0 = E_OK / ENODEV / EIO
// Matches psci_bind_fallbacks() fb_poweroff callback signature.
FUNC_BEGIN mtk_rtc_bbpu_poweroff
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    ADR_ABS x9, g_rtc_pmic_rd16
    ldr x19, [x9]
    ADR_ABS x9, g_rtc_pmic_wr16
    ldr x20, [x9]
    cbz x19, 9f
    cbz x20, 9f

    // 1. Unlock RTC write interface
    mov w0, #RTC_PROT
    movz w1, #RTC_UNLOCK1
    blr x20
    bl rtc_bbpu_trigger
    cbnz w0, 8f

    mov w0, #RTC_PROT
    movz w1, #RTC_UNLOCK2
    blr x20
    bl rtc_bbpu_trigger
    cbnz w0, 8f

    // 2. Disable 32K export when no RTC GPIO users
    mov w0, #RTC_PDN1
    blr x19
    mov w9, #RTC_PDN1_GPIO_MASK
    tst w0, w9
    b.ne 1f
    mov w0, #RTC_CON
    blr x19
    orr w1, w0, #RTC_CON_F32KOB
    mov w0, #RTC_CON
    blr x20
    bl rtc_bbpu_trigger
    cbnz w0, 8f

1:
    // 3. Pull PWRBB low (KEY|AUTO|PWREN, bit 2 clear)
    mov w0, #RTC_BBPU
    movz w1, #RTC_BBPU_PWDN
    blr x20
    bl rtc_bbpu_trigger

8:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
9:
    mov w0, #ENODEV
    b 8b
FUNC_END mtk_rtc_bbpu_poweroff
