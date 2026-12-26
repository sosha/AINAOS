# Stock runtime truth (issue #4)

Read-only capture from the running BLU Pure XL on 2026-12-03, over ADB as root
(Magisk). Nothing was written to the device. The serial number, IMSI and other
subscriber identifiers are redacted in the committed logs.

- Build: `BLU/BLU_PURE_XL/BLU_PURE_XL:5.1/P0010UU/1442407219:user/release-keys`
- Kernel: `3.10.72+ #1 SMP PREEMPT Wed Aug 17 20:54:26 CST 2016 aarch64`
- SoC: MT6795 (`androidboot.hardware=mt6795`)
- Method: `adb shell su -c 'cat ...'` / `dmesg` / sysfs reads, then redaction.

The raw captures are in `docs/hardware/stock-runtime/`. `/proc/device-tree` is
not exposed on this 3.10 kernel (`/sys/firmware/devicetree/base` is absent), so
the stock DTB was extracted from `reference/firmware/boot.img` (offset
`0x624511`, size `0x6D19`) for the panel/touch/CCCI nodes; that binary is not
committed.

## Memory

| Fact | Value | Evidence |
|---|---|---|
| Nominal RAM | 3 GB | product spec, 64 GB/3 GB variant |
| `MemTotal` | `2,775,776 kB` (2.647 GiB) | `meminfo.txt` |
| Physical System RAM | `0x40000000-0xEBFFFFFF` (2.6875 GiB) | `iomem.txt` |
| Second RAM bank | `0xF0200000-0xF1FBFFFF` (29.75 MiB) | `iomem.txt` |
| Top of RAM | `0xF1FBFFFF` | `iomem.txt` |
| Kernel code/data | `0x40080000-0x40D68FFF`, `0x40DD0000-0x41150857` | `iomem.txt` |

The main bank crosses the 2 GiB boundary at `0xC0000000`, which confirms this
is the 3 GB variant, not 2 GB. `README.md` and `PLAN.md` already carry the
corrected value.

## Storage

| Fact | Value | Evidence |
|---|---|---|
| eMMC sectors | `122,142,720` x 512 B | `mmc-size.txt` |
| eMMC bytes | `62,537,072,640` B (`0xE8F800000`, ~58.2 GiB) | computed |
| Kernel view | `61,071,360` 1 KiB blocks | `partitions.txt` |
| Last GPT entry | `sgpt` at `0xE8F780000`, size `0x80000`, ends at device end | `pgpt.img` / scatter |
| Boot areas | `mmcblk0boot0`, `mmcblk0boot1`, 4 MiB each | `partitions.txt` |

The full-dump plan and the old `0xE9000000` correction are in
`docs/hardware/emmc-layout.md`.

## Console and display

| Fact | Value | Evidence |
|---|---|---|
| Boot console | `ttyMT0` = UART0 `0x11002000`, 921600 8N1 | `cmdline.txt` |
| Secondary console | `tty0` | `cmdline.txt` |
| Panel | `gn_smd_s6e3ha0_wqhd`, Samsung S6E3HA0, 1440x2560 | `cmdline.txt` |
| Framebuffer name | `mtkfb` | `fb.txt` |
| Visible mode | `1440x2560` | `fb.txt` |
| Virtual size | `1440,10240` (double/triple buffer) | `fb.txt` |
| Stride | `5760` bytes = 1440 x 4 | `fb.txt` |
| Bits per pixel | `32` | `fb.txt` |
| VRAM size | `vram=67108864` (64 MiB) | `cmdline.txt` |
| Framebuffer base | **not exposed** (no `phys_addr`; `MTKFB@0` has no `reg`) | sysfs / DTB |
| Backlight | controlled through LCM; `/sys/class/backlight` is empty | dmesg / sysfs |

`fb_base` is still unknown; this is the gap tracked by issue #17.

## Touch and input

| Fact | Value | Evidence |
|---|---|---|
| Touch controller | Synaptics `synaptics_dsx_i2c` (RMI4) | `input-devices.txt` |
| I2C bus/address | I2C2 `0x11009000`, slave `0x20` (`2-0020`) | `i2c-devices.txt`, sysfs |
| Input node | `/dev/input/event3` (`synaptics_dsx_i2c`) | `input-devices.txt` |
| Framework wrapper | `mtk-tpd`, `/dev/input/event4` | `input-devices.txt` |
| Resolution | ABS_X 0..1440, ABS_Y 0..2560, 10 slots | `input-devices.txt` |
| Touch interrupt | EINT6 (`TOUCH_PANEL@6` in the stock DTB) | extracted DTB |
| Reset GPIO | **not exposed** by stock sysfs/DTB | sysfs / DTB |

The reset line is set by the stock board file, not by a DTB property, so it
cannot be read from the live system. The touch controller/bus/address and INT
(EINT6) are confirmed; the reset GPIO remains the open item in issue #5.

## I2C map

| Bus | Devices |
|---|---|
| 0 | `0x18` BU6429AF, `0x22` LC898212AF, `0x28` DW9718AF, `0x38` AK7345AF, `0x48` LC898122AF, `0x60` TPS62363, `0x6c` AD5820AF, `0x6d` CAM_CAL_DRV, `0x7f` kd_camera_hw |
| 1 | `0x68` da9210, `0x75` tps6128x |
| 2 | `0x20` synaptics-tpd, `0x6b` bq24192, `0x7f` kd_camera_hw_bus2 |
| 3 | `0x28` pn544, `0x34` sound_NXPExtSpk, `0x3a` CwMcuSensor |
| 4 | `0x10` ak4375 |

Bus bases are `0x11007000`, `0x11008000`, `0x11009000`, `0x11010000`,
`0x11011000` (I2C0..I2C4), confirmed by `iomem.txt`.

## Modem / CCCI

`/proc/iomem` exposes **no** modem/CCCI reserved-memory range on this kernel;
the only large regions are the two System RAM banks. The stock DTB has the CCCI
DMA node:

- `MDCLDMA@0x200F0000`: `0x200F0000` + `0x3000`, `0x200E0000` + `0x3000`,
  `0x1020A000` + `0x1000`, `md_smem_size = 0x200000`.
- `/sys/kernel/ccci/` exists (`aat`, `boot`, `debug`, `kcfg_setting`, `md_en`,
  `mdsys1`, `version`), but does not publish a RAM window.

The reserved range is therefore **unknown**; the DMA register bases above are
the only firm addresses. Do not map the `0x200E0000`/`0x200F0000` area as
normal RAM without checking the modem image first.

## Interrupts

`interrupts.txt` is the full `/proc/interrupts`. Key lines:

- PPI `30` (`arch_timer`) is the live tick source; PPIs `29-30` are the
  generic timer.
- SPIs `96-103` are `mtk_cpuxgpt0..7`; `110` thermal; `111/112/114` MSDC;
  `116-120` I2C; `150` SPI1; `154` MUSB; `157` PTP.
- EINT lines listed are `ACCDET`, `iddig`, `mt6331`, `mt6332`; `TOUCH_PANEL`
  (EINT6) is not present in the current snapshot.

## Raw logs

| File | Contents |
|---|---|
| `stock-runtime/cmdline.txt` | `/proc/cmdline`, serial redacted |
| `stock-runtime/meminfo.txt` | `/proc/meminfo` |
| `stock-runtime/partitions.txt` | `/proc/partitions` |
| `stock-runtime/iomem.txt` | `/proc/iomem` |
| `stock-runtime/interrupts.txt` | `/proc/interrupts` |
| `stock-runtime/input-devices.txt` | `/proc/bus/input/devices` |
| `stock-runtime/fb.txt` | `fb0` name/mode/stride/bpp |
| `stock-runtime/i2c-devices.txt` | I2C bus/address to driver name |
| `stock-runtime/gpio.txt` | `/sys/kernel/debug/gpio` (header only) |
| `stock-runtime/getprop-redacted.txt` | `getprop`, identifiers redacted |
| `stock-runtime/uname.txt`, `version.txt` | kernel identity |
| `stock-runtime/mmc-size.txt` | eMMC sector count |
