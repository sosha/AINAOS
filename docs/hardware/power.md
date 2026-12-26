# Charger, battery and power (issue #47)

Status: partial. The charger register interface, PMIC AUXADC read path, and
battery curve are implemented and covered with QEMU mocks. The AUXADC
register sequence is derived from the MT6795 kernel source, but its result
and the percentage curve have not yet been compared with stock readings on
the BLU Pure XL. This document records what is known, what remains
assumption, and what requires a hardware session.

Evidence base: stock read-only captures in `docs/hardware/stock-runtime/`
(`i2c-devices.txt` and the bus map summarised in `stock-runtime.md`),
`docs/archive/PLAN-2026-11-28.md` §2.5/§4, the TI bq24192 datasheet for the register bit layout,
and the LineageOS MT6795 kernel tree (`docs/hardware/lineage-kernel.md`)
for the PMIC_WRAP window and PMIC identity.

## Charger: bq24192 on I2C2 0x6b

`stock-runtime.md` records bus 2 as `0x20` synaptics-tpd, `0x6b` bq24192,
`0x7f` kd_camera_hw_bus2. The bq24192 is a 4.5 A I2C-controlled single-cell
switch-mode charger; the driver only depends on three registers:

| Register | Name | Use here |
| --- | --- | --- |
| `0x08` | System Status | charge state, input presence |
| `0x09` | Fault | why charging stopped |
| `0x0A` | Vendor / Part / Revision | part probe (`[7:3] == 0x18`) |

`0x08` bit layout (datasheet, not yet re-read on silicon):

| Bits | Field | Meaning |
| --- | --- | --- |
| `[7:6]` | VBUS_STAT | `00` none, `01` USB host, `10` adapter, `11` OTG |
| `[5:4]` | CHRG_STAT | `00` not charging, `01` precharge, `10` fast charge, `11` done |
| `[3]` | DPM_STAT | input current limited by DPM |
| `[2]` | PG_STAT | power good |
| `[1]` | THERM_STAT | thermal regulation |
| `[0]` | VSYS_STAT | in minimum system voltage regulation |

`hal/charger_hal.S` exposes:

- `charger_probe()` — read `0x0A`, require `(val & 0xF8) == 0x18`.
- `charger_status()` / `charger_fault()` — raw `0x08` / `0x09` bytes.
- `charger_is_charging(reg08)` — precharge or fast charge.
- `charger_state(reg08)` — `0` no-input, `1` charging, `2` full,
  `3` discharging, for the shell and tests.

Transfers go through `i2c2_write_read()` from `hal/i2c_hal.S`, the same
1-byte-register-address + 1-byte-data pattern the Synaptics driver uses.

## Battery voltage: gap

The MT6795 does not read pack voltage from the charger; stock uses the
PMIC AUXADC behind the PMIC_WRAP window at `0x1000D000` (`docs/archive/PLAN-2026-11-28.md`
§2.5; SPI161 per `mt6795.dtsi:344`). **PMIC identity correction
(2026-12):** earlier drafts assumed MT6397. The LineageOS kernel tree's
PWRAP HAL defines dual slaves **MT6331 + MT6332** and its defconfig
leaves `CONFIG_MTK_PMIC_MT6397` unset — treat MT6331/MT6332 as the
PureXL PMIC pair until silicon says otherwise (see
`lineage-kernel.md` §3.4). PWRAP window offsets are now known from
`pwrap_hal.h` (`MUX_SEL+0x00`, `WRAP_EN+0x04`, `MAN_EN/CMD/RDATA
+0x60..0x68`, `WACS0_EN/CMD/RDATA +0x70..0x7C`, `INT_EN/FLG/CLR
+0xAC..0xB8`, `CRC_EN+0xCC`, `TIMER_EN+0xD0`; MT6332 bank base `0x8000`).
To convert a channel reading into millivolts we still need:

1. silicon confirmation of the PWRAP indirect-access sequence above (the
   offsets are kernel-sourced, not yet exercised on our hardware);
2. the AUXADC control register that selects the battery channel and starts a
   conversion, plus its ready/valid bit — **now answered from the kernel
   tree** (`drivers/misc/mediatek/power/mt6795/pmic_auxadc.c`, see
   `lineage-kernel.md` §4): MT6332 channel 0 = BATSNS (battery), ch5 =
   VCHRIN; data registers MT6331 `0x0700` / MT6332 `0x8800` (+2 per
   channel), ready = bit15, value = low 12 bits; request registers
   `0x072C` / `0x885C`. WACS2 encoding for indirect access:
   `cmd = (write<<31) | ((adr>>1)<<16) | wdata` to `WACS2_CMD+0xA0`.
   The stock conversion is in-tree (`pmic_auxadc.c`): BATSNS uses a
   2:1 divider, `mv = raw * 2 * 3200 / 4096` (12-bit, 3200 mV FS).
   `battery_mv()` now implements that sequence (BATSNS_EN, MT6331 AP
   clock config, CLEAR/SET request on MT6332 RQST0, ready poll on
   ADC0 bit15) and is QEMU-tested via a fake PMIC register file
   (`tests/unit/test_battery_aux.sh`).
3. the channel's resistor divider ratio and reference (what the stock
   `fuel gauge`/`battery` HAL uses), which sets the mV scale factor.
   The MT6332 fuel gauge register `FGADC_CON0 = 0x8C28` is identified in
   the kernel tree; the scaling itself is still open.

What remains is silicon confirmation: compare `battery` output against
stock's reading on the same charge state before trusting the percentage.
`battery_mv()` executes the AUXADC sequence on MT6795 and returns
`-ENODEV`/`-ETIMEDOUT` when the conversion cannot complete; the shell then
prints `battery: mv=unknown`.

**PMIC reset (answers #48's PMIC map, kernel-sourced):** `TOP_RST_MISC`
MT6331 `0x0166` (SET `0x0168`, CLR `0x016A`), MT6332 `0x80C2` (`0x80C4`);
b0 = `RG_WDTRSTB_EN`, b1 = `RG_WDTRSTB_MODE`. Digital reset = CLR b1,
SET b0 on both chips; full reset = SET both bits. Shortcut already in
tree (`mtk_wdt.c`): `pwrap_write(0x0168, 0x3); pwrap_write(0x80C4, 0x3)`.
Power-off remains via RTC BBPU: the kernel HAL unlocks
(`rtc_writeif_unlock` → `RTC_PROT` unlock1/2 + trigger), writes
`KEY|AUTO|PWREN` with bit2 clear to `RTC_BBPU`, and triggers
(`mtk_rtc_hal.c:240-254`) — all through `pwrap_write`, so no MMIO base
is needed. `RTC_BASE = 0x8000` is the historical define (commented out
at `mt_rtc_hw.h:14`, no active definition in-tree), so BBPU at PWRAP
address `0x8000` is best-available until silicon confirmation. The
`hal/reset_hal.S` TOPRGU fallback stays primary until the PWRAP sequence
is silicon-confirmed (#137); see `lineage-kernel.md` §4. Update
(2026-12-15): both PWRAP sequences are now implemented in
`hal/reset_hal.S` (`platform_poweroff_fallback` BBPU pull-low with
charger-held TOPRGU reset tail; PMIC full-reset second layer in
`platform_reset_fallback`) and QEMU-tested via `test_reset.sh` fake
registers; on-silicon poweroff/reboot cycling is the remaining
acceptance check.

Until the silicon comparison above is done, percentages from real
AUXADC millivolts should be treated as provisional; the curve itself
is exercised host-side via injected voltages and fake-raw injection.

## Percentage curve

`battery_pct(mV)` interpolates linearly between these points and clamps
outside them:

| mV | 3000 | 3300 | 3600 | 3720 | 3840 | 4000 | 4200 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| % | 0 | 0 | 20 | 50 | 80 | 95 | 100 |

This is a coarse 1S Li-ion shape, not a calibrated gauge. The acceptance
criterion for #47 ("percentage tracks the stock reading within a few points")
cannot be signed off against QEMU numbers; it needs a stock `dumpsys battery`
/ sysfs reading alongside our own on the device, which is why the issue stays
open.

## Shell interface

```
battery                  # mv, percent, charge state, fault byte
battery check            # "battery: ok", or warn + PSCI SYSTEM_OFF
battery inject <mv> <status>   # QEMU only: script the mock
```

Example (QEMU, default mock):

```
battery: mv=4020 pct=95 state=charging
battery: fault=0x0000000000000000
```

`battery check` only powers off when the pack is at or below 5% **and** not
charging, so a device on the charger at 0% keeps running. The shutdown uses
the existing PSCI conduit in `kernel/shell/shell.S` (`SYSTEM_OFF`, SMC on
MT6795, HVC under QEMU), so it is the same path as `poweroff` (#48).

## QEMU mock

`virt` has no bq24192 and no PMIC. `hal/i2c_hal.S` already answers the stock
device map from a scripted table so `i2c scan` matches silicon addresses;
slaves it does not model are now delegated to `charger_mock_reg_byte()` in
`hal/charger_hal.S`, which serves:

- `0x08` from `g_charger_mock_status` (default `0x64`: USB host, fast
  charge, power good),
- `0x09` from `g_charger_mock_fault` (default 0),
- `0x0A` as `0x18` (bq24192 part number),
- `battery_mv()` from `g_battery_mock_mv` (default 4020).

`tests/unit/test_battery.sh` drives all of the above, including the
no-input / full / charging classification, the interpolated 70% point at
3800 mV, a malformed inject that must not partially commit state, and the
0%-not-charging shutdown.

## Open items (hardware session)

1. Capture PMIC_WRAP + AUXADC register accesses while stock reads battery
   level (e.g. `cat /sys/class/power_supply/battery/voltage_now` under
   tracing, or a register dump of `0x1000D000..0x1000D0FF`).
2. Confirm the bq24192 `0x08`/`0x09` values against a charger hot/cold
   cycle with `i2cdetect`/`i2cget` (read-only).
3. Compare our percentage against stock at several known voltages, then
   either accept the curve or replace it with the stock table.
4. Feed the low-battery check from the init heartbeat, not only from the
   shell, once (1) is trustworthy.
