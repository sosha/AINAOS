# Touch, panel and framebuffer identification (issue #5)

Hardware variants confirmed on this exact BLU Pure XL unit. Evidence:
read-only stock captures of 2026-12-03 in `docs/hardware/stock-runtime/`
(`cmdline.txt`, `fb.txt`, `input-devices.txt`, `i2c-devices.txt`,
`interrupts.txt`, summarised in `stock-runtime.md`), the stock DTB extracted
from `reference/firmware/boot.img` (offset `0x624511`, size `0x6D19`; binary
not committed), and a live read-only re-verification over ADB on 2026-12-11
(fb0 sysfs, I2C sysfs, `getevent -pl`). `su dmesg` on this kernel contains
no synaptics/lcm/mtkfb lines, so identification rests on cmdline + sysfs +
getevent + DTB.

## Panel

- `/proc/cmdline` carries `lcm=1-gn_smd_s6e3ha0_wqhd`, `fps=5886`,
  `vram=67108864` (64 MiB).
- Panel confirmed: Samsung S6E3HA0, `gn_smd_s6e3ha0_wqhd`, 1440x2560,
  DSI command mode (see `docs/bringup-log.md`).

## Framebuffer (stock kernel)

| Fact | Value | Source |
|---|---|---|
| Name | `mtkfb` | `fb.txt`, live sysfs |
| Visible mode | `1440x2560` (`U:1440x2560p-0`) | `fb.txt` |
| Virtual size | `1440,10240` | `fb.txt`, live sysfs |
| Stride | `5760` bytes = 1440 x 4 | `fb.txt`, live sysfs |
| Bits per pixel | `32` | `fb.txt`, live sysfs |
| Base address | **not exposed** (no `phys_addr` in sysfs; `MTKFB@0` DTB node has no `reg`) | sysfs / DTB |

The stock framebuffer base is therefore not recorded — it is not exposed.
(Note: the static DTB `memory@00000000` node claims only 488 MiB
`0x40000000 + 0x1E800000`; runtime `/proc/meminfo` reports ≈2.65 GiB —
the bootloader patches the memory description, so the static DTB is
not authoritative for installed RAM. Forensic correction pass,
2026-11-19. Stock touch/PMIC/AK4375 drivers are built into the
kernel — no loadable modules exist on stock.)
(The LK framebuffer base AINAOS reuses, observed on device as
`0xF1FC0000`, is the LK left-over, tracked separately in #17, not the
stock `mtkfb` allocation.)

## Touch controller

| Fact | Value | Source |
|---|---|---|
| Controller | Synaptics DSX (RMI4), device name `synaptics_dsx_i2c` | `input-devices.txt`, `getevent -pl` |
| I2C client | `synaptics-tpd` (modalias `i2c:synaptics-tpd`) | `i2c-devices.txt`, live sysfs |
| Bus / address | I2C2 (base `0x11009000`), slave `0x20` → `2-0020` | sysfs path, `i2c-devices.txt` |
| Sysfs path | `/devices/bus.2/11009000.I2C2/i2c-2/2-0020/input/input3` | `input-devices.txt` |
| Raw input node | `/dev/input/event3` (`synaptics_dsx_i2c`) | `input-devices.txt` |
| Framework wrapper | `mtk-tpd`, `/dev/input/event4` | `input-devices.txt` |
| Interrupt | EINT6, `TOUCH_PANEL` (`mediatek,TOUCH_PANEL-eint` in the stock DTB); trigger level+edge (`interrupts=<0x06 0x02>`), debounce 0 — salvaged from the 2026-11-19 forensic reports (`~/android` CLAUDE_VERIFICATION_REPORT, since deleted). EINT6 is an interrupt-controller line, **not** GPIO6; the physical GPIO carrying it is not established (forensic correction pass) | extracted DTB |
| I2C4 speed | `def_speed` 0x8C (140) on BLU (AK4375 codec bus; Allview reference is 0x82) | DTB comparison, 2026-11-19 report |
| Reset GPIO | **not exposed** — no reset property in the stock DTB (re-checked 2026-12-11: `TOUCH_PANEL@6` present, no synaptics/reset node) and nothing in sysfs; driven from the stock board file per `stock-runtime.md` | DTB / sysfs |

Capabilities from `getevent -pl /dev/input/event3` (live, 2026-12-11):
`INPUT_PROP_DIRECT`; `BTN_TOUCH`, `BTN_TOOL_FINGER`, `KEY_POWER`,
`KEY_BACK`, `KEY_HOMEPAGE` and further keys; `ABS_MT_SLOT` 0..9,
`ABS_MT_POSITION_X` 0..1439, `ABS_MT_POSITION_Y` 0..2559,
`ABS_MT_TOUCH_MAJOR`/`ABS_MT_TOUCH_MINOR` 0..32, `ABS_MT_TRACKING_ID`
0..65535 — i.e. 10-point multitouch over the full 1440x2560 panel.
(Earlier shorthand "0..1440 / 0..2560" rounded the reported maxima.)

EINTC register map (kernel `mach/eint.h`, base `EINTC@0x1000B000`,
SPI 153; verified 2026-12-14): `STA+0x000`, `INTACK+0x040`,
`MASK+0x080` (SET `+0x0C0`, CLR `+0x100`), `SENS+0x140` (SET/CLR
`+0x180/+0x1C0`), `SOFT+0x200`, `POL+0x300` (SET/CLR `+0x340/+0x380`),
debounce enables `D0..D2_EN+0x400/420/440`, `DBNC+0x500` (SET/CLR
`+0x600/+0x700`, 4-bit fields), `DEINT_CON+0x800`/`SEL+0x840`,
`EEVT+0x900`, `RAW_STA+0xA00`, `EMUL+0xF00`. 192 EINT lines; the stock
DTB lists 189–192 as deint-capable (`mt6795.dtsi:315-327`). This is the
programming surface for wiring EINT6 (touch) in the #45 driver.
**Recovered 2026-12-14** from the shipped appended DTB
(`lineage-kernel.md` §7): all 17 assignments — ACCDET@0 (256 ms
debounce), MSDC1_INS@1 (1 ms), FINGER@3, WIFI@4, TOUCH_PANEL@6
(type 2, debounce 0), EXT_BUCK_OC@7, ALS@8, SENSOR_HUB@9, MSE@12,
MHALL@13 (256 ms), IRQ_NFC@41, FOCUS_KEY@84 (50 ms), NFC@98, GYRO@105,
DSI_TE_1@107, TAKEN_KEY@124 (50 ms), MHL@134. The physical GPIO carrying
each EINT line still needs pinmux/DCT data (or measurement).

Identification used `getevent -pl` plus `/proc/bus/input/devices`; no live
`getevent -l` touch stream was captured, as the capability listing already
provides the device name and event codes. The EINT6 line does not appear in
the 2026-12-03 `/proc/interrupts` snapshot (`stock-runtime.md`); it is
sourced from the DTB.

## Status against #5 acceptance

- Touch controller, I2C bus/address and INT (EINT6) named above; the reset
  GPIO is not exposed by the stock system and remains the one unknown —
  the #45 touch driver work will need it from the vendor board files.
  Cross-check (2026-12, `lineage-kernel.md` §4): the LineageOS MT6795
  kernel tree's defconfig (X2 Xtreme sibling) selects a Goodix
  GT9XX-hotknot touch instead, with the full GT9xx register map
  (`0x814A` sensor id, `0x814E` coords, slave `0x5D` strap `0x14`,
  I2C2, falling-edge INT). That is config-dependent BSP selection; the
  Synaptics evidence above is from the actual PureXL stock runtime and
  stays authoritative — if a unit ever scans GT9xx instead of `0x20`,
  fall back to the GT9xx protocol.
- Framebuffer stride/format recorded; base not exposed by stock.
- Panel confirmed as `gn_smd_s6e3ha0_wqhd`.

## AINAOS driver status (#44 I2C, #45 touch — QEMU-first)

Implemented in `hal/i2c_hal.S`, exercised on QEMU by
`tests/unit/test_touch_home.sh` + `test_gui.sh`; **not yet run on the
device** (next flashing session).

- **I2C (`#44`):** all five MT6795 buses (I2C0 `0x11007000`, I2C1
  `0x11008000`, I2C2 `0x11009000`, I2C3 `0x11010000`, I2C4 `0x11011000`,
  MT65xx v1 register map). PIO transfers through the DATA_PORT FIFO
  (wr/rd ≤ 8 bytes), combined write+read via WRRD mode, every poll
  bounded; timeout/ACK errors soft-reset and re-initialise the bus
  (`i2c_recover`, counted in `g_i2c_recover_count`) instead of hanging.
  Shell: `i2c scan [<bus>]` prints ACKing slaves. On QEMU the stock
  device map ACKs from a mock bitmap. **Clocking correction (2026-12,
  `lineage-kernel.md` §4):** the kernel's `i2c->clk` is 17062 kHz
  (273 MHz bus / 16), not 26 MHz, and TIMING fields store value−1 —
  so the current `0x051A` default runs at ~53 kHz, not ~100 kHz as the
  `i2c_hal.S` comment claims. Kernel-correct values: 100 kHz =
  `0x012A`, 300 kHz (GT9xx touch clock) = `0x001C`. Fix when the touch
  bring-up next touches `i2c_init` timing.
- **Touch (`#45`):** `touch_probe` selects RMI4 page 0 (`[0xFF,0x00]`)
  and reads F01 Query0 (manufacturer id) + product id from slave `0x20`
  on I2C2. `touch_poll` reads the F11-style packet (2 finger-status
  bytes + finger-0 record) and decodes 12-bit coords clamped to
  `ABS_MT_POSITION_X/Y` 0..1439 / 0..2559; the shell `touch poll` and
  `touch inject …` forms feed the existing `ui_tap` path. On QEMU a
  mock regfile serves the F01 queries and an injectable packet.
- **Remaining for device verification:** confirm the real F11 data
  register address (PDT-derived; the driver currently uses `0x12`,
  the common DSX layout — verify against the on-device PDT), wire
  EINT6, find the reset GPIO in the vendor board files, then check
  `i2c scan 2` finds `0x20`, probe prints mfr `0x01`, and physical taps
  land on the right tiles with no phantom touches.
