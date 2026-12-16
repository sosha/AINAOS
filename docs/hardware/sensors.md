# Sensors (accel / gyro / prox / compass / baro) — #119

**Status:** partially unblocked. The Gionee BSP cust tree (`reference/lineage-kernel`, not git-tracked — `/reference/` is ignored) yields **direct-confidence** bus/address/power facts for every sensor, superseding the daemon-list inference in `factory-init.md`. What remains hardware-gated is runtime chip-fit confirmation and calibration/EINT pinmux (EINT numbers in `input.md` are from stock DTB; the cust tree does not regenerate `cust_eint.h`).

All cust paths are relative to `reference/lineage-kernel/drivers/misc/mediatek/mach/mt6795/gionee6795_lwt_l1/`.

## Direct evidence — I2C3 sensor bus (cust files)

Every sensor in this cust tree sits on **I2C3** with **no PMIC LDO** (`power_id = MT65XX_POWER_NONE`) and **no batching**:

| Sensor | Chip (BSP dir) | i2c_num | i2c_addr | power_id | batch | Citation |
|---|---|---|---|---|---|---|
| Accel | MPU6050G (`-new`) | 3 | (chip-fixed) | NONE | false | `accelerometer/mpu6050g-new/cust_acc.c:8,10,14` |
| Gyro | MPU6050GY (`-new`) | 3 | (chip-fixed) | NONE | — | `gyroscope/mpu6050gy-new/cust_gyro.c:7,9` |
| ALS/PS | CM36652 (`-new`) | 3 | `{0x60,0,0,0}` | NONE | — | `alsps/cm36652-new/cust_alsps.c:7-8,11` |
| Baro | BMP180 (`-new`) | 3 | (chip-fixed) | NONE | — | `barometer/BMP180-new/cust_baro.c:8,10` |
| Mag | AKM8963 (`-new`) | 3 | (chip-fixed) | NONE | — | `magnetometer/akm8963-new/cust_mag.c:7,9` |

`cust_acc.c:8-14` full `acc_hw` literal:
```c
static struct acc_hw cust_acc_hw = {
    .i2c_num = 3,
    .direction = 7,
    .power_id = MT65XX_POWER_NONE,  /*!< LDO is not used */
    .power_vol= VOL_DEFAULT,
    .firlen = 0,             /* old value 16: don't enable LPF */
    .is_batch_supported = false,
};
```

### DTSI corroboration
`arch/arm64/boot/dts/mt6795.dtsi:722-728` — `I2C3@0x11010000 { compatible="mediatek,I2C3"; cell-index=3; reg=<0x11010000 0x1000>; interrupts=<0 87 0x8>; def_speed=<130>; }` (130 kHz). This matches the stock I2C3 map in `stock-runtime.md`.

### defconfig (x2xtreme_defconfig, BSP build)
Lines cite the enabled driver families: `947-952` `CONFIG_CUSTOM_KERNEL_{ACCELEROMETER,GYROSCOPE,ALSPS,MAGNETOMETER,BAROMETER}=y`; `1192 CM36652_NEW`, `1203 MPU6050G_NEW`, `1214 MPU6050GY_NEW`, `1221 AKM8963_NEW`, `1237 BMP180_NEW` all `=y`. Legacy (`MPU6050G`, `MPU6050GY`, `AKM8963`) are `is not set`; `SENSORHUB=""` (no hub).

### ACCDET (jack detection)
`accdet/accdet_custom_def.h:2` `#define ACCDET_EINT` (EINT-based, IRQ fallback on `:4`). `defconfig:1071 CONFIG_MTK_ACCDET=y`. `HIGH_VOL_MODE` (`:7`) → mic vol 6 (2.5 V) in `ACCDET_MIC_VOL` `:9`.

## What is still hardware-gated

1. **Chip-fit confirmation** — cust tree names the *expected* chips; runtime `dmesg`/sysfs probe still needed to confirm which are actually populated on this BLU unit (stock `CwMcuSensor@0x3a` on I2C3 per `stock-runtime.md` is a fused MCU, possibly an alternate to the discrete set above).
2. **EINT pinmux** — sensor EINT assignments (ALS@8, SENSOR_HUB@9, GYRO@105 …) are from the stock DTB (`input.md`); `cust_eint.h` is DCT-generated from the undecodable `codegen.dws`, so GPIO/pin numbers are not in the tree.
3. **Calibration / register maps** — vendor datasheets; not in the BSP tree.

## Prior gap inventory (pre-BSP, retained for context)

- Sensor daemons (one binds at runtime): `msensord`, `s62xd`, `ami304d`, `memsicd`, `memsicd3416x`, `akmd8975`, `akmd8963`, `akmd09911`, `bmm050d`, `bmm056d`, `mc6420d`, `qmc5983d`, `orientationd`, `geomagneticd`, `mc64xxd`, `mpud6050`, `AcdApiDaemon` — `factory-init.md` §4.
- Sysfs: `/sys/class/misc/m_gyro_misc/*`, `m_alsps_misc/{als,ps}{active,delay,batch,flush}`; nodes `/dev/gyroscope`, `/dev/gsensor`, `/dev/msensor`, `/dev/hwmsensor`, `/dev/als_ps`, `/dev/aal_als` — `factory-init.md` §4.
