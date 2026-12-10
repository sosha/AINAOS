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
| Interrupt | EINT6, `TOUCH_PANEL` (`mediatek,TOUCH_PANEL-eint` in the stock DTB) | extracted DTB |
| Reset GPIO | **not exposed** — no reset property in the stock DTB (re-checked 2026-12-11: `TOUCH_PANEL@6` present, no synaptics/reset node) and nothing in sysfs; driven from the stock board file per `stock-runtime.md` | DTB / sysfs |

Capabilities from `getevent -pl /dev/input/event3` (live, 2026-12-11):
`INPUT_PROP_DIRECT`; `BTN_TOUCH`, `BTN_TOOL_FINGER`, `KEY_POWER`,
`KEY_BACK`, `KEY_HOMEPAGE` and further keys; `ABS_MT_SLOT` 0..9,
`ABS_MT_POSITION_X` 0..1439, `ABS_MT_POSITION_Y` 0..2559,
`ABS_MT_TOUCH_MAJOR`/`ABS_MT_TOUCH_MINOR` 0..32, `ABS_MT_TRACKING_ID`
0..65535 — i.e. 10-point multitouch over the full 1440x2560 panel.
(Earlier shorthand "0..1440 / 0..2560" rounded the reported maxima.)

Identification used `getevent -pl` plus `/proc/bus/input/devices`; no live
`getevent -l` touch stream was captured, as the capability listing already
provides the device name and event codes. The EINT6 line does not appear in
the 2026-12-03 `/proc/interrupts` snapshot (`stock-runtime.md`); it is
sourced from the DTB.

## Status against #5 acceptance

- Touch controller, I2C bus/address and INT (EINT6) named above; the reset
  GPIO is not exposed by the stock system and remains the one unknown —
  the #45 touch driver work will need it from the vendor board files.
- Framebuffer stride/format recorded; base not exposed by stock.
- Panel confirmed as `gn_smd_s6e3ha0_wqhd`.
