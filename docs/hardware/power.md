# Charger, battery and power (issue #47)

Status: partial. The charger register interface and the battery curve are
implemented and covered in QEMU; the MT6397 AUXADC path that turns a real
battery into millivolts is **not** implemented because its register offsets
are unverified. This document records what is known, what is assumed, and
the exact gaps a hardware session needs to close.

Evidence base: stock read-only captures in `docs/hardware/stock-runtime/`
(`i2c-devices.txt` and the bus map summarised in `stock-runtime.md`),
`PLAN.md` §2.5/§4, and the TI bq24192 datasheet for the register bit layout.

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
MT6397 PMIC AUXADC behind the PMIC_WRAP window at `0x1000D000` (`PLAN.md`
§2.5). To convert a channel reading into millivolts we still need:

1. the PMIC_WRAP command/status/data window offsets for an indirect MT6397
   register access (or confirmation that the SPIs are already mapped);
2. the AUXADC control register that selects the battery channel and starts a
   conversion, plus its ready/valid bit;
3. the channel's resistor divider ratio and reference (what the stock
   `fuel gauge`/`battery` HAL uses), which sets the mV scale factor.

None of these are in the stock captures we hold, and guessing them would
produce a plausible-looking but wrong percentage. So `battery_mv()` returns
`-ENODEV` (`-19`) under `PLATFORM_MT6795` and the shell prints
`battery: mv=unknown` instead of a number. That is deliberate, not a TODO
left by accident.

Until then the percentage curve is exercised only with injected voltages.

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
