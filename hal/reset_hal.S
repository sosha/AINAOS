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
// The PMIC reset/power-off register map is still not in tree, so
// poweroff reuses this reset: a reset is preferable to a half-off
// hang, and it is only ever reached after PSCI has refused.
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

    // The reset should land here; if it does not, stay parked rather
    // than returning to a shell that cannot reset the SoC.
1:
    wfi
    b 1b
#endif
#endif
.size platform_reset_fallback, . - platform_reset_fallback
