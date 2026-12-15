# Sensors (accel / gyro / prox / compass) — research plan (#119)

**Status:** gated — post-demo + needs-hardware. Daemon list and sysfs classes are known; per-chip I2C addresses, register maps and calibration are not. This note is a plan + gap inventory, not a REA finding.

## What is already known (no hardware session)

| Fact | Value | Source |
|---|---|---|
| Sensor daemons (one binds at runtime) | `msensord`, `s62xd`, `ami304d`, `memsicd`, `memsicd3416x`, `akmd8975`, `akmd8963`, `akmd09911`, `bmm050d`, `bmm056d`, `mc6420d`, `qmc5983d`, `orientationd`, `geomagneticd`, `mc64xxd`, `mpud6050`, `AcdApiDaemon` | `factory-init.md` §4 |
| Sysfs misc classes | `/sys/class/misc/m_gyro_misc/*`, `m_alsps_misc/{als,ps}{active,delay,batch,flush}`; nodes `/dev/gyroscope`, `/dev/gsensor`, `/dev/msensor`, `/dev/hwmsensor`, `/dev/als_ps`, `/dev/aal_als` | `factory-init.md` §4 |
| I2C bus candidates | I2C3 has `0x3a CwMcuSensor`, `0x34 sound_NXPExtSpk`; bus map fully known (`stock-runtime.md`) | `stock-runtime.md` I2C map |

## What #119 must produce (hardware session, user's #137 track)

1. Which chip is physically fitted on this unit (runtime `dmesg`/sysfs probe on stock).
2. Per-chip I2C address + register map + calibration (vendor datasheets).
3. Interrupt wiring (EINT assignments from `input.md` EINTC table: ALS@8, SENSOR_HUB@9, MSE@12, MHALL@13, GYRO@105, DSI_TE_1@107 — physical GPIO/pinmux still missing).
4. One `docs/hardware/sensors.md` note citing `file:line` evidence.

## Blocked by

- `needs-hardware`; `priority/post-demo`.
