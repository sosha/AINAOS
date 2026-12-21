# Camera feasibility (#66, host research 2026-12-15)

Sources: MT6795 kernel tree (`STUFF/MTK SOURCE CODE/MT6795.kernel-master.zip`,
board `lcsh6795_lwt_l` = BLU Pure XL), stock runtime captures in
`docs/hardware/stock-runtime.md`. No hardware session was used; every
register/power fact below is from the in-tree stock sources.

## Verdict

**NO-GO for v1/demo scope. GO for a staged probe milestone.**

- Sensor power + identification (M1) is achievable now with primitives
  AINAOS already has (PWRAP LDO writes like VGP1, GPIO outputs like the
  touch reset, I2C reads).
- A captured frame needs the SENINF→ISP pipeline, whose tuning/3A stack
  is proprietary userspace in stock Android (not in the kernel tree).
  A fixed-exposure raw path may exist but is unconfirmed (M2).
- Full ISP capture with auto exposure/AF is a multi-week research
  project with hardware iteration, not a v1 deliverable (M3).

## Hardware map (in-tree evidence)

| Block | Address / identity | Evidence |
|---|---|---|
| Main sensor | Sony IMX214 (MIPI raw), I2C write ids `0x34`/`0x20`, ID regs `0x0016/0x0017` = `0x0214` | Board ships only `imx214_mipi_raw` in `lcsh6795_lwt_l/imgsensor/`; `get_imgsensor_id` tries both addresses |
| Front sensor | Not board-shipped; candidates from common `kd_sensorlist.c` (GC2355 `0x2355`, OV2722 `0x2722`, …) — identity needs a runtime probe | `kd_imgsensor.h` IDs; stock runtime lists `kd_camera_hw` adapters on I2C bus0/bus2 |
| MIPI RX analog (CSI0) | `0x10217000` (CSI1 `0x10218000`, CSI2 `0x10219000`) | `mt6795.dtsi` |
| SENINF (CSI digital) | `0x15008000`, range `0x4000` | `camera_isp.c:116` |
| ISP (IMGSYS) | `0x15000000`, range `0x10000` | `camera_isp.c:113` |
| MIPIRX config | `0x1500C000` | `camera_isp.c:120` |
| RX PLL | `0x10000000` region | `camera_isp.c:118` |
| Sensor rails | MT6331 LDOs: VCAM_IO 1.8 V, VCAM_A 2.8 V, VCAM_D 1.0 V (IMX214), VCAM_AF 2.8 V | `kd_camera_hw.c` power-on sequence; `mt_pm_ldo.h` power ids; DIGLDO_CON regs `0x0548+2n` in `upmu_hw.h` |
| MCLK | ISP-internal: `ISP+0x4200` bit29 (MCLK1 main, MCLK3 sub, MCLK2 main2) | `ISP_MCLK1_EN` in `camera_isp.c` |

## Power-on sequence (stock `kdCISModulePowerOn`, main sensor)

1. `ISP_MCLK1_EN(1)` — sensor master clock on.
2. `hwPowerOn(VCAM_D2, 1800)` → `hwPowerOn(VCAM_A, 2800)` →
   `hwPowerOn(VCAM_D, 1000)` (IMX214 DVDD) → `hwPowerOn(VCAM_A2/AF, 2800)`.
   All are PWRAP LDO writes of exactly the shape AINAOS already does
   for VGP1 (enable bit + VOSEL).
3. Reset: `CMRST` out 0 for 10 ms, then 1, wait 1 ms.
4. `CMPDN` out 1 (active; IMX214 is not the inverted OV16825 case).

All primitives exist in AINAOS today (PWRAP LDOs, GPIO out via
set triggers, MMIO). The only unknowns are the exact GPIO pin numbers
for `CAMERA_CMRST_PIN`/`CAMERA_CMPDN_PIN` and the camera I2C bus pins,
which live in the board's `cust_gpio_usage.h`/DCT (not extracted here;
the stock `kd_camera_hw` adapters at `0x7f` on bus0/bus2 in
`stock-runtime.md` suggest two sensor buses).

## Capture path analysis

Stock pipeline: sensor → MIPI CSI-2 → SENINF (`0x15008000`, lane/PLL
setup in the 380 KB `camera_isp.c` driver) → ISP (`0x15000000`, full
register programming incl. tuning tables embedded in the driver) →
DMA. 3A (AE/AF/AWB) and ISP tuning live in stock **userspace**
(`libisp`/`libcamdrv` .so, absent from the kernel tree); sensor OTP
calibration helpers exist in-tree (`imx214otp.c`), but the tuning
parameters they feed do not.

- **M2 raw bypass:** no documented SENINF direct-to-memory raw mode
  was found in-tree (the `_bypass` flag in `camera_isp.c:3515` is an
  internal ISP stage bypass, not a capture bypass). Whether SENINF
  can stream raw10 frames to a buffer without ISP programming is
  *unconfirmed* and needs register-level study of `seninf_reg.h`
  plus hardware experiments.
- **M3 full ISP:** register sequences exist in `camera_isp.c`, but
  extracting a minimal fixed-exposure path (sensor init tables from
  `imx214mipiraw_Sensor.c` (2426 lines, in-tree ✓), SENINF lane/PLL
  setup, ISP static tables) is a large transliteration with many
  hardware iterations and no 3A — images would be uncalibrated.

## Effort estimate

| Milestone | Scope | Estimate | Risk |
|---|---|---|---|
| M1 sensor probe | Rails+MCLK+reset+I2C ID read (main + front candidates) over the real camera bus | 1–3 days | Low (primitives proven); bus pinout resolution is the long pole |
| M2 raw frame | SENINF programming, DMA buffer, MIPI lane training | 2–4 weeks | Medium-high (undocumented raw mode; PLL/lane timing) |
| M3 usable capture | ISP static tuning + fixed exposure/AF strategy | 4–8+ weeks | High (proprietary 3A absent; per-unit calibration) |

## Recommendation

Keep camera out of the v1 demo scope (boot → LLM → GUI harness).
Approve M1 (sensor probe) as a future hardware-session objective —
it is cheap, de-risks everything downstream, and reuses proven
PWRAP/GPIO/I2C paths. Revisit M2 only if a SENINF raw-output mode
is confirmed from the register headers.
