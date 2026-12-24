// hal/reset_hal.S - last-resort SoC reset fallback (#48).
//
// PSCI SYSTEM_RESET / SYSTEM_OFF is the primary path (shell.S and
// syscall.S). If the firmware refuses it (the call returns) the only
// reset block with an address documented in this tree is MediaTek's
// TOPRGU at 0x10007000: boot/start.S disables its watchdog by writing
// the MTK_WDT_MODE key 0x22000000. The sequence below programs the
// watchdog with the vendor MODE key plus ENABLE|AUTO_RESTART, LENGTH=1,
// then the vendor RESTART (0x1971) and SWRST (0x1209) keys, which
// starts the counter and requests a software reset.
// PMIC layer (mt6331/mt6332 via PWRAP, docs/hardware/power.md):
// reset = TOP_RST_MISC SET bits (0x0168/0x80C4 = 0x3) as a second
// layer after TOPRGU; power-off = RTC BBPU pull-low (unlock seq,
// F32KOB if no RTC GPIO users, BBPU = KEY|AUTO|PWREN with bit2
// clear at PMIC address 0x8000), then ~1 s grace and a TOPRGU reset
// for the charger-held case, mirroring stock mt_power_off.
//
// platform_reset_fallback never returns on hardware. -DRESET_HAL_TEST
// (make resetself) swaps the MMIO for a fake register file so the
// QEMU test can assert the exact sequence without touching unmapped
// memory.

.equ TOPRGU_BASE,           0x10007000
.equ WDT_MODE,              0x00
.equ WDT_LENGTH,            0x04
.equ WDT_RESTART,           0x08
.equ WDT_SWRST,             0x0C
.equ WDT_MODE_KEY,          0x22000000
.equ WDT_MODE_EN,           1
.equ WDT_MODE_AUTO_RESTART, (1 << 4)
.equ WDT_RESTART_KEY,       0x1971
.equ WDT_SWRST_KEY,         0x1209
.equ WDT_MODE_EN_VALUE, WDT_MODE_KEY | WDT_MODE_EN | WDT_MODE_AUTO_RESTART

#ifdef RESET_HAL_TEST
.section .bss
.align 8
// Fake TOPRGU register file: one word per documented offset, plus a
// write counter. tests/unit/test_reset.sh reads these via `peek`
// after `debug on`.
.global g_reset_fake_regs
g_reset_fake_regs:
    .zero 32
.global g_reset_fake_count
g_reset_fake_count:
    .zero 8
// PMIC (PWRAP) write log for the power-off sequence: pairs of
// {addr, val} u32 words, up to 16 writes. test_reset.sh peeks these.
.global g_pmic_fake_writes
g_pmic_fake_writes:
    .zero 128
.global g_pmic_fake_count
g_pmic_fake_count:
    .zero 8
// Second-layer PMIC reset writes used by RESET_HAL_TEST:
// {0x0168, 3}, {0x80C4, 3}.
.global g_reset_pmic_fake_writes
g_reset_pmic_fake_writes:
    .zero 32
.global g_reset_pmic_fake_count
g_reset_pmic_fake_count:
    .zero 8
#endif

.section .text
.align 4

// platform_reset_fallback() -> x0 = 0 in the test build; never returns
// on hardware.
.global platform_reset_fallback
.type platform_reset_fallback, @function
platform_reset_fallback:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

#ifdef RESET_HAL_TEST
    adrp x9, g_reset_fake_regs
    add x9, x9, :lo12:g_reset_fake_regs
    ldr w10, =WDT_MODE_EN_VALUE
    str w10, [x9, #WDT_MODE]
    mov w10, #1
    str w10, [x9, #WDT_LENGTH]
    mov w10, #WDT_RESTART_KEY
    str w10, [x9, #WDT_RESTART]
    mov w10, #WDT_SWRST_KEY
    str w10, [x9, #WDT_SWRST]

    adrp x9, g_reset_fake_count
    add x9, x9, :lo12:g_reset_fake_count
    mov w10, #4
    str w10, [x9]

    adrp x9, g_reset_pmic_fake_writes
    add x9, x9, :lo12:g_reset_pmic_fake_writes
    mov w10, #0x0168
    str w10, [x9, #0]
    mov w10, #3
    str w10, [x9, #4]
    mov w10, #0x80C4
    str w10, [x9, #8]
    mov w10, #3
    str w10, [x9, #12]
    adrp x9, g_reset_pmic_fake_count
    add x9, x9, :lo12:g_reset_pmic_fake_count
    mov w10, #2
    str w10, [x9]

    mov x0, #0
    ldp x29, x30, [sp], #16
    ret
#else
#ifndef PLATFORM_MT6795
    // Non-MT6795 builds (QEMU virt): 0x10007000 is unmapped, so writing
    // it would take a synchronous abort instead of letting the caller
    // report refusal cleanly. Return 0: the shell prints its "fallback
    // returned" line and the syscall handlers convert to -EIO (#48 review).
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret
#else
    movz x9, #0x7000
    movk x9, #0x1000                 // TOPRGU_BASE = 0x10007000
    ldr w10, =WDT_MODE_EN_VALUE
    str w10, [x9, #WDT_MODE]
    mov w10, #1
    str w10, [x9, #WDT_LENGTH]
    mov w10, #WDT_RESTART_KEY
    str w10, [x9, #WDT_RESTART]
    mov w10, #WDT_SWRST_KEY
    str w10, [x9, #WDT_SWRST]
    dsb sy

    // Second layer (#48): PMIC full reset (TOP_RST_MISC SET both
    // bits on MT6331 + MT6332) in case the TOPRGU reset did not land.
    movz x0, #0x86A0
    movk x0, #0x0001, lsl #16        // 100000 us
    bl udelay
    mov x0, #0x0168
    mov x1, #3
    bl pwrap_write16
    mov x0, #0x80C4
    mov x1, #3
    bl pwrap_write16
    dsb sy

    // The reset should land here; if it does not, stay parked rather
    // than returning to a shell that cannot reset the SoC.
1:
    wfi
    b 1b
#endif
#endif
.size platform_reset_fallback, . - platform_reset_fallback

// ------------------------------------------------------------
// PMIC helpers (MT6795 PWRAP; faked under RESET_HAL_TEST).
// ------------------------------------------------------------

// pmic_wr16(x0 = adr, x1 = val) -> x0 = 0 ok / -1.
.type pmic_wr16, @function
pmic_wr16:
#ifdef RESET_HAL_TEST
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x9, g_pmic_fake_count
    add x9, x9, :lo12:g_pmic_fake_count
    ldr x10, [x9]
    cmp x10, #16
    b.hs 1f
    adrp x11, g_pmic_fake_writes
    add x11, x11, :lo12:g_pmic_fake_writes
    lsl x12, x10, #3
    add x11, x11, x12
    str w0, [x11, #0]
    str w1, [x11, #4]
    add x10, x10, #1
    str x10, [x9]
1:
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret
#elif defined(PLATFORM_MT6795)
    b pwrap_write16
#else
    mov x0, #-1
    ret
#endif

// pmic_rd16(x0 = adr) -> x0 = val or -1. Test fake reads 0 (no RTC
// GPIO users, CON = 0) so the F32KOB step is exercised deterministically.
.type pmic_rd16, @function
pmic_rd16:
#ifdef RESET_HAL_TEST
    mov x0, #0
    ret
#elif defined(PLATFORM_MT6795)
    b pwrap_read16
#else
    mov x0, #-1
    ret
#endif

// rtc_trigger() — write WRTGR=1 (PMIC 0x803C) and poll BBPU CBUSY
// (bit6 of 0x8000) clear, bounded. Clobbers x9-x12.
.type rtc_trigger, @function
rtc_trigger:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #0x803C
    mov x1, #1
    bl pmic_wr16
    mov w9, #0x10000
1:
    mov x0, #0x8000
    bl pmic_rd16
    tst x0, #0x40
    b.eq 2f
    subs w9, w9, #1
    b.ne 1b
2:
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// platform_poweroff_fallback() — PMIC power-off (#48).
// RTC BBPU pull-low via PWRAP (PMIC RTC window at 0x8000, same
// sequence as stock hal_rtc_bbpu_pwdn): unlock, F32KOB when no RTC
// GPIO users, then BBPU = KEY|AUTO|PWREN with bit2 clear. On
// hardware, if the SoC is still running after ~1 s (charger holds
// the PMIC up), fall through to the TOPRGU+PMIC reset for the
// charging-mode reboot, mirroring stock mt_power_off. Returns 0
// only in test/non-MT6795 builds (caller reports -EIO there).
// ------------------------------------------------------------
.global platform_poweroff_fallback
.type platform_poweroff_fallback, @function
platform_poweroff_fallback:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!

    // Unlock RTC write interface (UNLOCK1, trigger, UNLOCK2, trigger).
    mov x0, #0x8036
    movz x1, #0x586A
    bl pmic_wr16
    bl rtc_trigger
    mov x0, #0x8036
    movz x1, #0x9136
    bl pmic_wr16
    bl rtc_trigger

    // Disable 32K export when no RTC GPIO users (PDN1 & 0x1F00 == 0).
    mov x0, #0x802C
    bl pmic_rd16
    mov x9, #0x1F00
    tst x0, x9
    b.ne 1f
    mov x0, #0x803E
    bl pmic_rd16
    orr x1, x0, #0x20                // RTC_CON.F32KOB
    mov x0, #0x803E
    bl pmic_wr16
    bl rtc_trigger
1:
    // Pull PWRBB low: KEY|AUTO|PWREN, bit2 (BBPU) clear.
    mov x0, #0x8000
    movz x1, #0x4309
    bl pmic_wr16
    bl rtc_trigger

#if defined(PLATFORM_MT6795) && !defined(RESET_HAL_TEST)
    // Charger-held case: if we are still running after ~1 s, reset
    // into charging mode (stock mt_power_off semantics). Never
    // returns on hardware (reset fallback parks after firing).
    mov x19, #10
2:
    movz x0, #0x86A0
    movk x0, #0x0001, lsl #16        // 100000 us
    bl udelay
    subs x19, x19, #1
    b.ne 2b
    bl platform_reset_fallback
3:
    wfi
    b 3b
#endif
    mov x0, #0
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size platform_poweroff_fallback, . - platform_poweroff_fallback
