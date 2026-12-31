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
| Interrupt | EINT6, `TOUCH_PANEL` (`mediatek,TOUCH_PANEL-eint` in the stock DTB); trigger level+edge (`interrupts=<0x06 0x02>`), debounce 0. **Strong evidence the physical line is GPIO6**: the shipped BLU kernel's `synaptics_rmi4_probe` configures GPIO6 as input with pull-up immediately before the reset/power sequence (2026-12-14, stock-kernel disassembly) | extracted DTB + stock kernel |
| I2C4 speed | `def_speed` 0x8C (140) on BLU (AK4375 codec bus; Allview reference is 0x82) | DTB comparison, 2026-11-19 report |
| Reset GPIO | **GPIO102** (confirmed from the shipped BLU kernel's `synaptics_rmi4_probe`: mode=GPIO, dir=out, out=1, then active-low pulse 20 ms) | stock kernel disassembly |
| Power | **VGP1 @ 3000 mV** (`hwPowerOn(powerId=10, 3000, "TP")`; VOSEL=6) plus **GPIO90** driven high as a rail/switch enable before power-on | stock kernel disassembly |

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

- Touch controller, I2C bus/address, INT (EINT6/GPIO6), reset GPIO (102) and
  power (VGP1 3.0 V + GPIO90) are now named from stock runtime and stock
  kernel disassembly. The #45 driver work can use them directly.
  Cross-check (2026-12, `lineage-kernel.md` §4): the LineageOS MT6795
  kernel tree's defconfig (X2 Xtreme sibling) selects a Goodix
  GT9XX-hotknot touch instead, with the full GT9xx register map
  (`0x814A` sensor id, `0x814E` coords, slave `0x5D` strap `0x14`,
  I2C2, falling-edge INT). That is config-dependent BSP selection; the
  Synaptics evidence above is from the actual PureXL stock runtime and
  stays authoritative — if a unit ever scans GT9xx instead of `0x20`,
  fall back to the GT9xx protocol.
  **TWRP confirmation (2026-12-14):** the in-tree TWRP 3.1.0 recovery
  kernel (`STUFF/IMGs/twrp-3.1.0-0-x2xtreme.img`, extracted offline)
  binds Gionee's `gn_s3718` Synaptics DSX driver
  (`synaptics_dsx_i2c.c`, `synaptics_dsx_fw_update.c`,
  `synaptics_dsx_rmi_dev.c`, `synaptics_dsx_test_reporting.c`) — probe
  prints `mtk-tpd: synaptics I2C Touchscreen Driver` and
  `synaptics config_id = %s`, and rejects non-Synaptics parts by
  manufacturer ID. The sibling `synaptics/` driver dir from the Lineage
  kernel ZIP is copied to `reference/lineage-kernel/` (its
  `tpd_custom_synaptics.h` sets `TPD_I2C_ADDR 0x20`, matching sysfs);
  `gn_s3718` itself is not in that ZIP — same DSX codebase, Gionee
  customizations. Still missing for #45: RST GPIO number (generated
  headers), PDT-derived F11 data register (driver assumes `0x12`), and
  the live `config_id`/FW version string (one `dmesg` line in TWRP).
- **Source-level probe sequence (2026-12, BSP `synaptics_dsx_i2c.c`):**
  the Lineage BSP's `synaptics_rmi4_probe` (line 2879+) does, in order:
  SMBus byte-data check → `GPIO_CTP_EINT_PIN` mode=EINT/dir=in/pull-up
  (`:2899-2902`) → `GPIO_CTP_RST_PIN` mode=GPIO/dir=out/out=1 (`:2904-2906`)
  → reset + power (`GPIO_CTP_EN_PIN` / `TPD_POWER_SOURCE`, `:2909+`). All
  these pin macros are DCT-generated (`cust_gpio_usage.h`, undecodable) —
  so the BSP source *confirms the probe ordering and the reset-high +
  pull-up pattern* that the stock-kernel disassembly observed (GPIO102
  reset, GPIO6 EINT, VGP1 power), but the numeric pin values still come
  from the stock side. Two divergences to record: BSP
  `tpd_custom_synaptics.h:9` sets `TPD_I2C_BUS 0` (the Gionee template
  default) whereas the stock BLU runtime observes the TP on I2C2; and
  the BSP probe powers the TP rail from `VOL_1800` (`:2915`) while stock
  disassembly saw VGP1 @ 3000 mV. Both are config-dependent; the stock
  runtime stays authoritative for AINAOS #45.
- Framebuffer stride/format recorded; base not exposed by stock.
- Panel confirmed as `gn_smd_s6e3ha0_wqhd`.

## AINAOS driver status (#44 I2C, #45 touch — QEMU-first)

Implemented in `hal/i2c_hal.S`, exercised on QEMU by
`tests/unit/test_touch_home.sh` + `test_gui.sh`. **Hardware-verified
2026-12-14:** the MT6795 probe (GPIO102 reset + GPIO90/VGP1 3.0 V power +
split write/read) ACKs at `0x20` and completes the F01 identity reads
(expdb: `PROBE final=0x0`); physical taps verified working on āinaUI
HOME via the F12 poll path (see `docs/bringup-log.md`).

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
- **RMI4 layout (vendor-verified 2026-12-14):** PDT entries are 6 bytes
  `[query][cmd][ctrl][data][intr_src][fn]` from `0xE9` down to `>0x0A`;
  the probe caches the F01/F11/F12 bases from the PDT (no hardcoded data
  base), sets F01 Ctrl0 `CONFIGURED`, derives the finger count from F11
  Query1 bits[2:0], and `touch_poll` reads status bytes + the 5-byte
  finger-0 record `[x>>4][y>>4][x_lo|y_lo<<4][wx|wy<<4][z]` (2-bit status).
  The shell idle loop polls touch on MT6795 and taps `ui_tap` on the
  down-edge only; edges are expdb-logged (`TPD1=`/`TPD0=`).
- **Device verification (2026-12-14, done):** physical taps on āinaUI HOME
  tiles react via the polled F12 path (`TPD1=`/`TPD0=` edge records in
  expdb; no phantom or repeated taps observed). Remaining optional work:
  EINT6 interrupt-driven input (polled path works without it) and
  F12 multi-touch beyond finger 0 (sufficient for taps as-is).
