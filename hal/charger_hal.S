// MT6795 charger/battery HAL (#47, Phase 5).
//
// Charger: TI bq24192 on I2C bus 2 at slave 0x6b. The address and part come
// from the stock runtime (docs/hardware/stock-runtime.md lists `0x6b bq24192`
// on bus 2), so this driver only assumes the address ACKs; nothing about the
// silicon register values is guessed beyond the datasheet bit layout.
//
// REG08 System Status is the source of charge state:
//   [7:6] VBUS_STAT  00 none, 01 USB host, 10 adapter, 11 OTG
//   [5:4] CHRG_STAT  00 not charging, 01 precharge, 10 fast charge, 11 done
//   [3]   DPM_STAT   [2] PG_STAT   [1] THERM_STAT   [0] VSYS_STAT
// REG09 is the fault register, REG0A[7:3] the part number (0x18 = bq24192).
//
// Battery voltage on MT6795 comes from the MT6332 AUXADC BATSNS
// channel (ch0), read through PMIC_WRAP exactly like stock
// PMIC_IMM_GetOneChannelValue (pmic_auxadc.c): enable ADCIN_BATSNS,
// AP-user clock config on MT6331, CLEAR/SET request pulse on MT6332
// RQST0, poll ADC0 bit15 ready, raw = bits[11:0], and
// mv = raw * 2 * 3200 / 4096 (2:1 divider, 3200 mV full-range).
// Register map: docs/hardware/lineage-kernel.md (PMIC section) and
// docs/hardware/power.md. -DBAT_AUXADC_TEST swaps the PWRAP reads/
// writes for a fake register file so QEMU can drive the sequence.
//
// QEMU: virt has no bq24192, so i2c_hal.S routes slaves it does not model to
// charger_mock_reg_byte(), which serves a scripted REG08/REG09/REG0A plus an
// injectable battery voltage, mirroring the kpd and touch mocks.

.equ CHG_I2C_BUS,     2
.equ CHG_I2C_ADDR,    0x6b
.equ BQ_REG_STATUS,   0x08
.equ BQ_REG_FAULT,    0x09
.equ BQ_REG_VENDOR,   0x0A
.equ BQ_PART_MASK,    0xF8
.equ BQ_PART_24192,   0x18           // REG0A[7:3], revision in [2:0]
.equ BQ_VBUS_MASK,    0xC0
.equ BQ_CHRG_MASK,    0x30
.equ BQ_CHRG_PRE,     0x10
.equ BQ_CHRG_FAST,    0x20
.equ BQ_CHRG_DONE,    0x30
.equ ENODEV_CHG,      -19

.section .data
.balign 4
.global g_charger_mock_status
g_charger_mock_status: .word 0x64     // QEMU: USB host + fast charge + PG
.global g_charger_mock_fault
g_charger_mock_fault:  .word 0
.global g_battery_mock_mv
g_battery_mock_mv:     .word 4020
.global g_bat_fake_raw
g_bat_fake_raw:        .word 0        // BAT_AUXADC_TEST: scripted ADC0 raw (0xFFFF = never ready)
#ifdef BAT_AUXADC_TEST
.section .bss
.balign 8
g_bat_fake_regs:
    .skip 4096                       // 2048 halfwords, index = (adr>>1)&0x1FFF
#endif
.section .data

.section .rodata
.balign 4
// Coarse 1S Li-ion curve: uncalibrated, but monotonic and honest about being
// a shape, not a measurement. 10 mV resolution is below the ADC noise floor.
batt_curve_mv:
    .word 3000, 3300, 3600, 3720, 3840, 4000, 4200
batt_curve_pct:
    .word 0, 0, 20, 50, 80, 95, 100

.section .text
.align 4

// charger_reg_read(w0 = register) -> x0 = byte or -errno
// Initialises bus 2 first so the helper is safe to call standalone.
.type charger_reg_read, @function
charger_reg_read:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #16
    strb w0, [sp]                    // write phase: register address
    mov w0, #CHG_I2C_BUS
    bl i2c_init
    mov w0, #CHG_I2C_ADDR
    mov x1, sp
    mov w2, #1
    add x3, sp, #8                   // read phase: one data byte
    mov w4, #1
    bl i2c2_write_read
    cbnz x0, 1f
    ldrb w0, [sp, #8]
1:
    add sp, sp, #16
    ldp x29, x30, [sp], #16
    ret

// charger_probe() -> x0 = 0 if a bq24192 answers, else -ENODEV.
.global charger_probe
.type charger_probe, @function
charger_probe:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w0, #BQ_REG_VENDOR
    bl charger_reg_read
    tbnz x0, #63, 1f
    and w9, w0, #BQ_PART_MASK
    cmp w9, #BQ_PART_24192
    b.ne 1f
    mov w0, #0
    b 2f
1:
    mov x0, #ENODEV_CHG
2:
    ldp x29, x30, [sp], #16
    ret

// charger_status() -> x0 = REG08 byte or -errno
.global charger_status
.type charger_status, @function
charger_status:
    mov w0, #BQ_REG_STATUS
    b charger_reg_read

// charger_fault() -> x0 = REG09 byte or -errno
.global charger_fault
.type charger_fault, @function
charger_fault:
    mov w0, #BQ_REG_FAULT
    b charger_reg_read

// charger_is_charging(w0 = REG08) -> w0 = 1 while precharge/fast charge.
.global charger_is_charging
.type charger_is_charging, @function
charger_is_charging:
    and w9, w0, #BQ_CHRG_MASK
    cmp w9, #BQ_CHRG_PRE
    b.eq 1f
    cmp w9, #BQ_CHRG_FAST
    b.eq 1f
    mov w0, #0
    ret
1:
    mov w0, #1
    ret

// charger_state(w0 = REG08) -> w0 = 0 unavailable, 1 charging, 2 full,
// 3 discharging. No VBUS is the normal battery-powered discharging state;
// REG08 alone cannot tell that apart from a physically absent battery.
.equ CHG_ST_NOINPUT,     0
.equ CHG_ST_CHARGING,    1
.equ CHG_ST_FULL,        2
.equ CHG_ST_DISCHARGING, 3

.global charger_state
.type charger_state, @function
charger_state:
    and w9, w0, #BQ_VBUS_MASK
    cbz w9, 1f
    and w9, w0, #BQ_CHRG_MASK
    cmp w9, #BQ_CHRG_DONE
    b.eq 2f
    cmp w9, #BQ_CHRG_PRE
    b.eq 3f
    cmp w9, #BQ_CHRG_FAST
    b.eq 3f
    mov w0, #CHG_ST_DISCHARGING
    ret
1:
    mov w0, #CHG_ST_DISCHARGING
    ret
2:
    mov w0, #CHG_ST_FULL
    ret
3:
    mov w0, #CHG_ST_CHARGING
    ret

// pmic_rd16/pm ic_wr16 — PWRAP accessors for the AUXADC sequence.
// Real build: hal/i2c_hal.S pwrap_read16/pwrap_write16 (MT6795).
// BAT_AUXADC_TEST: fake register file; a write to RQST0_SET (0x885E)
// with bit0 set latches ADC0 (0x8800) = ready | g_bat_fake_raw[11:0]
// (raw 0xFFFF = never ready, for the timeout path). Other platforms: -1.
.type pmic_rd16, @function
pmic_rd16:
#ifdef BAT_AUXADC_TEST
    adrp x9, g_bat_fake_regs
    add x9, x9, :lo12:g_bat_fake_regs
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

.type pmic_wr16, @function
pmic_wr16:
#ifdef BAT_AUXADC_TEST
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // adr
    mov x20, x1                      // val
    adrp x9, g_bat_fake_regs
    add x9, x9, :lo12:g_bat_fake_regs
    lsr x10, x19, #1
    and x10, x10, #0x1FFF
    strh w20, [x9, x10, lsl #1]
    movz x10, #0x885E
    cmp x19, x10                     // MT6332 RQST0_SET?
    b.ne 1f
    tst w20, #1
    b.eq 1f
    adrp x9, g_bat_fake_raw
    add x9, x9, :lo12:g_bat_fake_raw
    ldr w10, [x9]
    movz w11, #0xFFFF
    cmp w10, w11
    b.eq 2f                          // sentinel: conversion never completes
    and w10, w10, #0x0FFF
    movz w11, #0x8000
    orr w10, w10, w11                // ready bit15 | raw
    b 3f
2:
    and w10, w10, #0x0FFF            // no ready bit: poll will time out
3:
    adrp x9, g_bat_fake_regs
    add x9, x9, :lo12:g_bat_fake_regs
    mov w11, #0x8800
    lsr w11, w11, #1
    and w11, w11, #0x1FFF
    strh w10, [x9, w11, uxtw #1]
1:
    mov x0, #0
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#elif defined(PLATFORM_MT6795)
    b pwrap_write16
#else
    mov x0, #-1
    ret
#endif

// pmic_rmw16(x0 = adr, x1 = mask, x2 = bits) -> x0 = 0 / -1.
// Read-modify-write one masked field (stock pmic_config_interface).
.type pmic_rmw16, @function
pmic_rmw16:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov x19, x0                      // adr
    mov x20, x1                      // mask
    mov x21, x2                      // bits
    bl pmic_rd16
    cmn x0, #1
    b.eq 1f
    bic x0, x0, x20
    orr x0, x0, x21
    mov x1, x0
    mov x0, x19
    bl pmic_wr16
1:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// battery_mv() -> x0 = millivolts or -errno.
// MT6332 AUXADC BATSNS (ch0) via PWRAP, stock sequence:
// BATSNS_EN -> MT6331 AP clock config -> CLEAR/SET request ->
// poll ADC0 bit15 -> raw bits[11:0] -> mv = raw*2*3200/4096.
// QEMU (non-MT6795, non-test): the injectable mock voltage.
.global battery_mv
.type battery_mv, @function
battery_mv:
#if defined(PLATFORM_MT6795) || defined(BAT_AUXADC_TEST)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    // ADCIN_BATSNS_EN: MT6332 CON10 (0x887C) bit5.
    mov x0, #0x887C
    mov x1, #0x20
    mov x2, #0x20
    bl pmic_rmw16
    cbnz x0, bat_mv_fail
    // AP-user AUXADC clocks on MT6331: ck_aon/md/gps = 0 (CON0 bits15-13).
    mov x0, #0x0738
    mov x1, #0xE000
    mov x2, #0
    bl pmic_rmw16
    cbnz x0, bat_mv_fail
    // Data reuse select = 3 (CON7 bits[2:1]).
    mov x0, #0x0746
    mov x1, #0x6
    mov x2, #0x6
    bl pmic_rmw16
    cbnz x0, bat_mv_fail

    // Request: CLEAR pulse (RQST0_CLR bit0 = 1 then 0), then SET.
    mov x0, #0x8860
    mov x1, #1
    mov x2, #1
    bl pmic_rmw16
    mov x0, #0x8860
    mov x1, #1
    mov x2, #0
    bl pmic_rmw16
    mov x0, #0x885E
    mov x1, #1
    mov x2, #1
    bl pmic_rmw16
    cbnz x0, bat_mv_fail
    mov x0, #1
    bl udelay

    // Poll ADC0 (0x8800) ready bit15, ~10 ms bound.
    mov x19, #10000
1:
    mov x0, #0x8800
    bl pmic_rd16
    cmn x0, #1
    b.eq bat_mv_fail
    tst x0, #0x8000
    b.ne 2f
    mov x0, #1
    bl udelay
    subs x19, x19, #1
    b.ne 1b
    mov x0, #-110                    // -ETIMEDOUT
    b bat_mv_done
2:
    mov x20, x0                      // keep the ready read
    // CLEAR the request again (stock clears after sampling).
    mov x0, #0x8860
    mov x1, #1
    mov x2, #1
    bl pmic_rmw16
    mov x0, #0x8860
    mov x1, #1
    mov x2, #0
    bl pmic_rmw16
    and x0, x20, #0x0FFF             // raw 12-bit
    mov w9, #25
    mul w0, w0, w9
    lsr w0, w0, #4                   // mv = raw * 2 * 3200 / 4096
    b bat_mv_done
bat_mv_fail:
    mov x0, #ENODEV_CHG
bat_mv_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#else
    adrp x9, g_battery_mock_mv
    add x9, x9, :lo12:g_battery_mock_mv
    ldr w0, [x9]
    ret
#endif

// battery_pct(w0 = mV) -> w0 = 0..100, piecewise-linear between curve points.
.global battery_pct
.type battery_pct, @function
battery_pct:
    cmp w0, #3000
    b.lo 9f
    adr x9, batt_curve_mv
    adr x10, batt_curve_pct
    mov w11, #0
1:
    cmp w11, #6
    b.hs 8f                          // at or above the last point
    add x12, x11, #1
    ldr w13, [x9, x12, lsl #2]
    cmp w0, w13
    b.lo 2f
    add w11, w11, #1
    b 1b
2:
    ldr w14, [x9, w11, uxtw #2]      // lo_mv
    ldr w15, [x10, w11, uxtw #2]     // lo_pct
    add x12, x11, #1
    ldr w16, [x9, x12, lsl #2]       // hi_mv
    ldr w17, [x10, x12, lsl #2]      // hi_pct
    sub w0, w0, w14
    sub w13, w16, w14
    sub w17, w17, w15
    mul w0, w0, w17
    udiv w0, w0, w13
    add w0, w0, w15
    ret
8:
    mov w0, #100
    ret
9:
    mov w0, #0
    ret

#ifndef PLATFORM_MT6795
// charger_mock_reg_byte(w0 = bus, w1 = addr7, w2 = reg) -> w0 = byte.
// Called from i2c_hal.S's mock_reg_byte for slaves it does not model.
// Must preserve x19-x26 (the I2C mock loop keeps its state there).
.global charger_mock_reg_byte
.type charger_mock_reg_byte, @function
charger_mock_reg_byte:
    cmp w0, #CHG_I2C_BUS
    b.ne 9f
    cmp w1, #CHG_I2C_ADDR
    b.ne 9f
    cmp w2, #BQ_REG_STATUS
    b.eq 1f
    cmp w2, #BQ_REG_FAULT
    b.eq 2f
    cmp w2, #BQ_REG_VENDOR
    b.eq 3f
    b 9f
1:
    adrp x9, g_charger_mock_status
    add x9, x9, :lo12:g_charger_mock_status
    ldr w0, [x9]
    ret
2:
    adrp x9, g_charger_mock_fault
    add x9, x9, :lo12:g_charger_mock_fault
    ldr w0, [x9]
    ret
3:
    mov w0, #BQ_PART_24192
    ret
9:
    mov w0, #0
    ret
#endif
