# LineageOS PureXL Kernel — Hardware Notes for AINAOS

**Source:** `lineageos-purexl-kernel`, extracted to the gitignored local
reference area `reference/lineage-kernel/` (356 files, ~8 MB: DTS files,
defconfig, and the mmc-host/usb20/pmic/ldo/keypad/lcm/i2c/uart/rtc driver
dirs and mach headers cited below; Goodix/fuel-gauge firmware blobs
excluded). The original Downloads checkout was deleted after copying.
Linux 3.10.104 (`Makefile`: VERSION=3, PATCHLEVEL=10, SUBLEVEL=104,
NAME="TOSSUG Baby Fish") — a MediaTek BSP tree for the MT6795 / BLU Pure XL.
Citations below use paths relative to that tree (= relative to
`reference/lineage-kernel/` for the copied subset).
Board DTS: `arch/arm64/boot/dts/gionee6795_lwt_l1.dts` (the Pure XL target in
`docs/archive/PLAN-2026-11-28.md`), which includes `mt6795.dtsi` + `cust_eint.dtsi`. **Note:**
`cust_eint.dtsi` is not present in this checkout (it is build-generated from
the MTK project config upstream); EINT numbers must come from the drivers
or the stock DTB on-device.

**Method:** register bases/IRQs below are quoted from the DTS with
`file:line` citations. Where this tree disagrees with AINAOS docs or the
stock DTB, both values are recorded with provenance — the on-device stock
DTB remains authoritative for the Pure XL; this kernel's DTS is a generic
MT6795 BSP DTS (it contains sloppy bits, e.g. the `CPUXGPT@0x10002000`
node whose `reg` is actually `0x10200000`, and a commented-out I2C4 node).

---

## 1. SoC fundamentals (mt6795.dtsi)

- **CPUs:** 8× Cortex-A53. `reg` 0–3 (cluster 0) and `0x100`–`0x103`
  (cluster 1) — matches the #25 cluster-1 note. `enable-method = "mt-boot"`,
  `cpu-release-addr = <0x40000200>` for every CPU, `clock-frequency =
  2000000000` (`mt6795.dtsi:61-132`, `gionee6795_lwt_cu.dts:17-88` — the
  `_cu` board file repeats the same CPU table; `_l1` inherits it).
  The `0x40000200` release mailbox is the MTK secondary-boot path
  (alternative to PSCI CPU_ON, which AINAOS `kernel/smp/smp.S` uses).
- **GIC:** `mtk,mt-gic` at `0x10221000` + `0x10222000` + a third window at
  `0x10200620` (inside MCUCFG space — the MTK security/CIRQ extension
  registers relevant to #111 SPI routing). FIQ `<1 9>` (`mt6795.dtsi:164-172`).
- **Timer:** `arm,armv8-timer`, PPIs 13 (secure phys), 14 (non-secure phys),
  11 (virtual), 10 (hypervisor), `clock-frequency = 13000000`
  (`mt6795.dtsi:244-251`) — the 13 MHz CNTFRQ the #137 session measured.
- **APXGPT** (AP timer): `0x10008000`, SPI 152, 13 MHz (`mt6795.dtsi:237-242`)
  — the same block AINAOS's PMU-fallback notes reference.
- **Reserved memory:** `reserve-memory-ccci_md1`, 0x5200000 bytes (82 MiB),
  32 MiB aligned, alloc-ranges `0x40000000..0xC0000000` (`mt6795.dtsi:147-153`)
  — modem (CCCI) carve-out. AINAOS ignores the modem; relevant only as
  "do not treat all of the first GiB window as free RAM on a stock-booted
  payload" (LK already owns the layout by the time we run).
- **Memory size — three-way disagreement, record all:** `mt6795.dtsi`
  says RAM `0x40000000` size `0x40000000` (1 GiB); the board override
  `gionee6795_lwt_l1.dts:17` narrows it to `0x1E800000` (488 MiB, top
  `0x5E800000`) — the kernel's working view; the defconfig separately
  claims `CONFIG_MAX_DRAM_SIZE_SUPPORT=0x10000000` (256 MiB). The Pure XL
  physically has 3 GiB and the AINAOS boot banner expects 3 GB. LK owns
  the real DRAM map by the time we run; treat the DTS numbers as
  kernel-build bookkeeping, not silicon truth.
- **Console is triple-booked:** DTS bootargs say `ttyMT0` (UART0,
  `mt6795.dtsi:18`), but the defconfig cmdline says `ttyMT3` and the
  UART core prefers the bootloader port when set — the board console on
  this platform is **UART3 `0x11005000` at 921600** (which is what
  AINAOS uses). UART0 `0x11002000` is the micro-USB-connector debug UART,
  reachable only when the USB PHY is switched to UART mode. Do not
  trust the DTS `ttyMT0`.

## 2. Verified block map (AINAOS-relevant)

IRQ column below uses **DTS SPI numbers**. Conversions (do not mix):
`INTID = SPI + 32`; MTK legacy `*_IRQ_BIT_ID` constants in
`x_define_irq.h` are `SPI + 24`. The GIC's third DTS window
(`0x10200620`) is the polarity block, mapped third by `irq-mt-gic.c`.

| Block | Base | IRQ (SPI) | Source |
|-------|------|-----------|--------|
| CKSYS | `0x10000000` | — | dtsi:259 |
| INFRACFG_AO | `0x10001000` | — | dtsi:264 |
| PERICFG | `0x10003000` | — | dtsi:274 (confirms `usb-scoping.md` correction) |
| GPIO | `0x10005000` | — | dtsi:285 |
| TOPRGU | `0x10007000` | 128 | dtsi:303 (matches `hal/reset_hal.S`) |
| APXGPT | `0x10008000` | 152 | dtsi:237 |
| EINTC | `0x1000B000` | 153 | dtsi:315 (max 192 EINTs) |
| PMIC_WRAP | `0x1000D000` | 161 | dtsi:344 (confirms #47 target address) |
| KP (keypad) | `0x10010000` | 162 | dtsi:360 (matches `hal/kpd_hal.S`) |
| GIC | `0x10221000`/`0x10222000`/`0x10200620` | FIQ PPI9 | dtsi:164 |
| MCUCFG | `0x10200000` | 71 | dtsi:421 |
| AP_DMA + UART DMA | `0x11000000` (+0x380..0x700 windows) | 103–110 | dtsi:604-662 |
| AUXADC (AP side) | `0x11001000` | 76 | dtsi:610 (distinct from MT6397 PMIC AUXADC) |
| UART0/1/2/3 | `0x11002000/3000/4000/5000` | 91/92/93/94 | dtsi:664-690 (INTID = SPI+32; UART0 INTID 123 ✓) |
| PWM | `0x11006000` | 77 | dtsi:692 |
| I2C0–I2C3 | `0x11007000/8000/9000/10000` | 84/85/86/87 | dtsi:698-728 |
| I2C4 | `0x11011000` | 88 | dtsi:731 — **commented out** in this DTS |
| SPI1 | `0x1100A000` | 118 | dtsi:740 |
| USB0 (MUSB) | `0x11200000` (+`0x11210000` window) | **73 per this DTS** | dtsi:785-798 |
| AUDIO | `0x11220000` | 142 | dtsi:800 |
| MSDC0 (eMMC) | `0x11230000` | 79 | dtsi:28 |
| MSDC1/2/3 | `0x11240000/5000/6000` | 80/81/82 | dtsi:35-54 |
| USB3/SSUSB | `0x11270000` (+SIF `0x11280000`, SIF2 `0x11290000`) | 122/123 | dtsi:941-956 |
| MMSYS_CONFIG | `0x14000000` | 203 | dtsi:985 |
| DISP_OVL0/1 | `0x1400C000/0x1400D000` | 188/189 | dtsi:1059-1089 |
| DISP_RDMA0/1/2 | `0x1400E000/0x1400F000/0x14010000` | 190/191/192 | dtsi:1061-1091 |
| DSI0/DSI1, DPI | `0x1401B000/0x1401C000/0x1401D000` | 200/201/202 | dtsi:1074-1105 |
| DISP_PWM0 | `0x1401E000` | — | dtsi:1077 |
| MM_MUTEX | `0x14020000` | 177 | dtsi:1079,1231 |
| MIPI_TX0/1 | `0x10215000/0x10216000` | 138/139 | dtsi:1083-1113 |

USB0 node parameters (`mt6795.dtsi:785-798`): `mode = <2>`,
`multipoint = <1>`, `dyn_fifo = <1>`, `soft_con = <1>`, `dma = <1>`,
`num_eps = <16>`, `dma_channels = <8>`, reg windows `0x11200000` and
`0x11210000` (the second window is the PHY/SIF side — confirm in the musb
driver before relying on it).

### PERICFG clock gates (0x10003000)

From `mt_clkmgr.h` in this tree: `PDN0_SET +0x08` (write mask = gate),
`PDN0_CLR +0x10` (write mask = ungate), `PDN0_STA +0x18`. Gate bits:
USB0=10 (confirms `usb-scoping.md`), MSDC30_0..3=13..16, UART0..3=19..22,
I2C0..4=23..27, AUXADC(AP)=28, SPI0=29; infra gates KP=48, PMICWRAP=55.
So e.g. ungating MSDC0 = write `1<<13` to `0x10003010`; ungating UART3 =
`1<<22`. Kernel `mt_reg_base.h` values (`PERICFG_BASE 0xF0003000` etc.)
are the `0xF0000000` virt aliases — bare metal uses the physical bases.

## 3. Discrepancies to resolve on-device (#137)

1. **USB controller paths and IRQs:** USB0 MUSB at `0x11200000` uses
   GIC SPI **73**. The SSUSB/MU3D node at `0x11270000` names IRQ 122
   `musb-hdrc` and IRQ 123 `xhci` (`dtsi:941-954`). A TWRP runtime check
   finds the live UDC under `11270000.USB3/musb-hdrc` and Linux IRQ 154
   for `GIC musb-hdrc`; Linux IRQ 154 maps to GIC SPI 122. This resolves
   the active gadget path and shows that AINAOS's current USB0 backend is
   aimed at a different controller.
2. **RAM size:** DTS (1 GiB / 488 MiB) vs physical 3 GiB — use LK's map.
3. **I2C4:** commented out here; AINAOS `i2c_hal` supports bus 4. Whether
   the Pure XL routes I2C4 is a board question (check stock DTB / scans).
4. **PMIC identity:** AINAOS docs assumed MT6397. This tree's PWRAP HAL
   defines dual slaves **MT6331 + MT6332** (`pwrap_hal.h:28-29`) and the
   defconfig leaves `CONFIG_MTK_PMIC_MT6397` unset — the PureXL PMIC is
   MT6331/MT6332 behind PMIC_WRAP `0x1000D000` (SPI161). `power.md`
   corrected accordingly. PWRAP window offsets (kernel `pwrap_hal.h`):
   `MUX_SEL+0x00`, `WRAP_EN+0x04`, `SI_CK_CON+0x14`, `MAN_EN/CMD/RDATA
   +0x60..0x68`, `WACS0_EN/CMD/RDATA +0x70..0x7C` (WACS1 `+0x84…`,
   WACS2 `+0x98…`), `INT_EN/FLG/CLR +0xAC..0xB8`, `CRC_EN+0xCC`,
   `TIMER_EN+0xD0`. MT6332 bank base `0x8000` (16-bit PMIC regs).

## 4. Driver findings

(Extracted from the MTK BSP drivers in this tree; appended as reviewed.
MTK BSP code lives under `drivers/misc/mediatek/` — `mmc-host/`, `usb20/`,
`mu3phy/`, `pmic_wrap/`, `power/`, `keypad/`, `lcm/`, `mach/mt6795/` —
not under the usual upstream driver paths.)

### Touch — Goodix GT9xx family (not Synaptics)

- `arch/arm64/configs/x2xtreme_defconfig` (the only arm64 defconfig in
  this tree; Allview X2 Xtreme, same MT6795 family) selects
  `CONFIG_TOUCHSCREEN_MTK_GT9XX_HOTKNOT=y`.
- PureXL board config `mach/mt6795/gionee6795_lwt_l1/touchpanel/` carries
  four candidate configs: `GT1151/`, `GT818B-fpga/`, `GT9XX/`,
  `GT9XX_hotknot/`. Which one ships depends on the project Makefile —
  all are Goodix GT9-series.
- GT9XX header (`.../GT9XX/tpd_custom_gt9xx.h`): `TPD_I2C_NUMBER=2`
  (I2C2 — agrees with AINAOS's bus choice), 16-bit register addressing,
  `GTP_INT_TRIGGER=1` (falling edge), touch power via a PMIC LDO
  (`PMIC_APP_CAP_TOUCH_VDD` in kernel headers; the PMIC itself is
  MT6331/MT6332 — see §3.4), calibration matrix `{962,0,0,0,1600,0,0,0}`.
  Registers: coords `0x814E`, sleep `0x8040`, sensor id `0x814A`, config
  `0x8047`, version `0x8140`, hw info `0x4220`, refresh `0x8056`.
- **Hotknot header is the real PureXL config**
  (`.../GT9XX_hotknot/tpd_custom_gt9xx.h`): `GTP_MAX_WIDTH=1440`,
  `GTP_MAX_HEIGHT=2560`, `TPD_I2C_NUMBER=2`, `GTP_INT_TRIGGER=1`
  (falling). (The plain `GT9XX/` header in the same board dir is a
  *sample* — 720×1280, "should cause the chip cannot work normally" —
  do not use its config blob.)
- **Slave address:** `I2C_BOARD_INFO("gt9xx", (0xBA >> 1))` = **0x5D**
  (`GT9XX_hotknot/gt9xx_driver.c:176`). The alternate strap **0x14** is
  selected by driving the INT pin during reset release
  (`GTP_GPIO_OUTPUT(GTP_INT_PORT, client->addr == 0x14)`,
  `gt9xx_driver.c:1560`) — standard GT9xx strap behavior.
- **RST/INT pins:** headers use generated `GPIO_CTP_RST_PIN` /
  `GPIO_CTP_EINT_PIN` (from `cust_eint.h`/`cust_gpio_usage.h`, absent
  here) — **not determinable from this tree**. The `102`/`6` values in
  the GT818B-fpga header belong to a different, non-compiled FPGA driver
  — do not use them. Also **EINT line numbers ≠ GPIO numbers**
  (`input.md`: EINT6 is an EINTC line; the carrying GPIO is unestablished).
  Reset sequence (`gt9xx_driver.c:1555-1578`): RST=0, INT=strap,
  2 ms, RST=1, ≥6 ms, int-sync; power-on adds RST/INT low 10 ms + LDO
  `VOL_2800`.
- **Resolution vs device evidence:** stock-runtime captures on the actual
  PureXL (`input.md`) identify the shipped controller as **Synaptics DSX
  RMI4 @0x20 on I2C2** (`synaptics_dsx_i2c`, sysfs `2-0020`). This kernel
  tree's defconfig is the X2 Xtreme sibling's and selects Goodix. **The
  on-device evidence wins for the PureXL:** RMI4 is primary; GT9xx above
  is the fallback for a Goodix-fitted unit (verify with I2C scan +
  `0x814A` read if `0x20` doesn't ACK).
- **AINAOS implication:** `hal/i2c_hal.S` `touch_probe` currently assumes
  a Synaptics DSX RMI4 at `0x20` on I2C2 (from QEMU-mock era assumptions).
  The kernel tree says the PureXL-family controller is Goodix GT9xx.
  Treat RMI4 probing as unproven for silicon; GT9xx register protocol
  above is the fallback plan if device scans find no RMI4 device.

### eMMC/MSDC (drivers/misc/mediatek/mmc-host/mt6795/)

- Hosts: MSDC0 `0x11230000` SPI79 (eMMC, 8-bit, boot host), MSDC1
  `0x11240000` SPI80 (microSD), MSDC2 `0x11250000` SPI81 (**disabled** on
  this board), MSDC3 `0x11260000` SPI82 (MT6630 combo SDIO). FIFO 128
  words, threshold 64 (`mt_sd.h:80-82`).
- Register map (`mt_sd.h:130-190`): `MSDC_CFG+0x00`, `IOCON+0x04`,
  `PS+0x08`, `INT+0x0C`, `INTEN+0x10`, `FIFOCS+0x14`, `TXDATA+0x18`,
  `RXDATA+0x1C`, `SDC_CFG+0x30`, `SDC_CMD+0x34`, `SDC_ARG+0x38`,
  `SDC_STS+0x3C`, `RESP0-3+0x40..`, `SDC_BLK_NUM+0x50`, `DMA_SA/CA/CTRL/
  CFG+0x90..`, `PATCH_BIT0/1+0xB0/B4`, `PAD_TUNE+0xEC`, `DAT_RDDLY0/1
  +0xF0/F4`, `VERSION+0x100`, EMMC50 pad/cmd/dat tunes `+0x180..`,
  `EMMC50_CFG0-4+0x208..`. (`mmc.md` register map matches.)
- `MSDC_CFG` bits (`mt_sd.h:280-292`): MODE b0, CKPDN b1, RST b2, PIO b3,
  CKDRVEN b4, BV18SDT b5, BV18PSS b6, **CKSTB b7 (RO)**, **CKDIV b8-15**,
  **CKMOD b16-17 (W1C)**, CKMOD_HS400 b18, START_BIT b19-20. Clock
  programming poll: write CKMOD/CKDIV (+HS400 src bit10), poll CKSTB,
  retry ×3, then write final CKDIV and re-poll (`sd.c:1004-1037`) —
  **always wait for CKSTB after divider changes**.
- Sources: `{200, 400, 800 MHz}` (`sd.c:1055`), MUX_MSDC50_0 values
  6/2/1 for 200/400/800 (`sd.c:2089-2095`) — same table as `mmc.md`.
  Divider modes (`sd.c:2144-2247`): legacy mode0 `div=ceil(hclk/(4·hz))`
  (AINAOS's mode); DDR mode2 / HS400 mode3 use the same formula then
  **register div = computed >> 1** (both-edge). `HOST_MAX_MCLK` 200 MHz.
- Board phases (Gionee L1 `board.c:464-496`): all edges **falling**,
  drive=2 on clk/cmd/dat/rst/ds, zero pad delays, HS400+DDR+UHS1 flags.
  `PAD_TUNE+0xEC`: DATWRDLY b0-4, DATRRDLY b8-12, CMDRDLY b16-20,
  CMDRRDLY b22-26, CLKTXDLY b27-31 (`mt_sd.h:468-472`).
- eMMC boot mode: **defines only** (`EMMC_CFG0` BOOTSTART/BOOTSTOP/
  BOOTMODE/BOOTACKDIS/BOOTWDLY/BOOTSUPP, `mt_sd.h:416-425`) — no kernel
  code programs it; preloader-owned. Nothing to copy for bare metal.

### I2C controllers & clocking (drivers/misc/mediatek/i2c/mt6795/)

- Registers (`mt_i2c.h:60-83`): `DATA_PORT+0x00`, `SLAVE_ADDR+0x04`,
  `INTR_MASK+0x08`, `INTR_STAT+0x0C`, `CONTROL+0x10`, `TRANSFER_LEN+0x14`,
  `TRANSAC_LEN+0x18`, `DELAY_LEN+0x1C`, `TIMING+0x20`, `START+0x24`,
  `EXT_CONF+0x28`, `FIFO_STAT+0x30`, `FIFO_THRESH+0x34`, `FIFO_ADDR_CLR
  +0x38`, `IO_CONFIG+0x40`, `HS+0x48`, `SOFTRESET+0x50`. FIFO is **8
  bytes** (`mt_i2c.h:89`) — matches AINAOS's ≤8-byte PIO constraint.
  CONTROL bits: RS b1, DMA_EN b2, CLK_EXT_EN b3, DIR_CHANGE b4,
  ACKERR_DET_EN b5, TRANSFER_LEN_CHANGE b6; kernel sets
  `ACKERR_DET_EN|CLK_EXT_EN` (+RS for HS/repeated-start, +DIR_CHANGE
  for WRRD) at probe (`i2c.c:840-852`).
- **Clock source is NOT 26 MHz:** the driver hardcodes
  `i2c->clk = 17062` (kHz) with the real derivation commented out —
  `mt_get_bus_freq()/16`, bus freq 273000 kHz → 17062 kHz (`i2c.c:828`).
  AINAOS's `i2c_hal` comment ("~100 kHz at 26 MHz") is therefore wrong
  twice over (source and encoding); see corrected values below.
- **Divider math** (`i2c_set_speed`, `i2c.c:150-270`):
  `sclk = hclk / (2 · sample · step)`, sample 1..8, step 1..64 (FS) or
  1..8 (HS), picks the closest result ≤ target (FS ≤ 400 kHz, HS ≤
  3400 kHz). Register fields store **value−1**: FS `TIMING` bits[10:8]
  = sample−1, bits[5:0] = step−1; HS bits[14:12] = sample−1,
  bits[10:8] = step−1 plus `HS` reg bit0 = 1.
  Corrected values at hclk = 17062 kHz:
  - **100 kHz:** sample=2, step=43 → `TIMING = 0x012A` (99.2 kHz)
  - **300 kHz** (GT9xx touch `I2C_MASTER_CLOCK`): sample=1, step=29 →
    `TIMING = 0x001C` (294 kHz; step=28 would give 304.7 kHz > target)
  - AINAOS's current `0x051A` = sample 6 × step 27 → **52.7 kHz** at the
    real source clock (safe but ~2× slower than intended; the comment's
    "sample_cnt=5, step_cnt=26 → 100 kHz at 26 MHz" ignores both the
    −1 field encoding and the 17062 kHz source).
- DTS `def_speed` (100/110/120/130 on I2C0–3) is a placeholder: probe
  reads it into the wrong field (`&pdev->id`, `i2c.c:1504`) and the
  driver defaults to `MAX_ST_MODE_SPEED` (100 kHz) unless the client
  sets its own speed. Ignore the DTS values.
- Bus clock gates: PERICFG bits 23..27 for I2C0..4 (§2) — AINAOS
  ungates per-bus in `i2c_init`, matching.

### USB MUSB + PHY (drivers/misc/mediatek/usb20/)

- **This tree builds MU3D/USB3, not MUSB:** defconfig has
  `CONFIG_USB_MTK_HDRC`/`GADGET`/`OTG` unset and `CONFIG_USB_MU3D_DRV=y`
  (`x2xtreme_defconfig:1242,1272-1275`). The MUSB code below is present
  but dead in this config — reference only. (AINAOS's descriptor work
  targets this block; the shipping kernel path is SSUSB `0x11270000`.)
- PERICFG reset (`usb20_otg_if.c:120-135`, verified verbatim): RMW
  **bit29 of PERICFG+0x00** (phys `0x10003000`): set, `mdelay(10)`,
  clear, then `usb_phy_poweron()`, then `USB_L1INTM=0x105`,
  `INTRTXE=1`, `INTRUSBE=0xF7`. Clock gating is clkmgr-refcounted
  (`MT_CG_INFRA_USB` + `MT_CG_INFRA_USB_MCU`, `usb20_phy.c:165-193`);
  `enable_phy_clock()` is an empty stub (PLL left as LK set it).
- PHY window: byte regs at **`0x11210800 + offset`**
  (`USB_SIF_BASE 0x11210000` + `0x800`). `usb_phy_poweron()`
  (`usb20_phy.c:316-356`): clock on, `udelay(50)`; clear force-UART
  bits `0x6B/0x04`, `0x6E/0x01`, `0x21/0x03`; BC11 SW off `0x1A/0x80`;
  DP/DM 100K pulls off `0x22` (`SET 0x04` then `CLR 0x03`); OTG enable
  `SET8(0x20,0x10)`; release force-suspend `CLR8(0x6A,0x04)`,
  `udelay(800)`; force device mode `0x6C` (CLR 0x10, SET 0x2E) +
  `0x6D=0x3E`. HS slew-rate calibration via ring-osc freq meter at
  SIF+0x800+0x11..0x17 (`usb20_phy.c:195-248`); BC1.2 detect toggles
  `0x1A/0x80`.
- Standalone USB0 MUSB IRQ: **SPI 73** (DTS + ISR `usb20.c:401-447` reads
  `USB_L1INTS & USB_L1INTM`). IDDIG: external EINT **63**, level-low,
  64-unit debounce (`usb20.h:4-9`, `usb20_host.c:346-354`).
  This describes the separate USB0 block at `0x11200000`; the live
  cable-facing SSUSB/MU3D UDC uses SPI 122 (Linux IRQ 154), as recorded in
  §11.
- Gadget FIFO defaults (MUSB reference): EP1–4 bulk 512 double-buffered,
  EP5/6 interrupt 512 single, EP7 bulk 512 single, EP8 iso 512 double
  (`usb20.c:65-82`).

### PMIC MT6331/MT6332, charger, AUXADC (answers #47/#48 gaps)

- Dual-slave PWRAP (§3.4 for window offsets). WACS2 encoding
  (`pwrap_hal.c:554-557`): `cmd = (write<<31) | ((adr>>1)<<16) | wdata`
  → `WACS2_CMD+0xA0`; poll FSM, 10000 µs timeouts. PMIC regs are
  16-bit: MT6331 base `0x0000`, MT6332 base `0x8000`.
- **Reset (solves #48's PMIC map):** `TOP_RST_MISC` MT6331 `0x0166`
  (SET `0x0168`, CLR `0x016A`), MT6332 `0x80C2` (`0x80C4`); b0 =
  `RG_WDTRSTB_EN`, b1 = `RG_WDTRSTB_MODE`. Digital reset = CLR b1 then
  SET b0 on both chips; full reset = SET both bits (`pmic.c:5570-5594`).
  Bare-metal shortcut already in tree (`mtk_wdt.c:342-346`):
  `pwrap_write(0x0168, 0x3); pwrap_write(0x80C4, 0x3)` (+ RSV swreg
  `0x0020` bit0). Still silicon-gate on #137 before AINAOS uses it;
  TOPRGU fallback remains primary until then.
- **Power-off:** RTC BBPU power-down (`mtk_rtc_hal.c:251-254`): write
  key/auto/PWREN with **bit2 clear** to `RTC_BBPU`. ⚠️ `RTC_BASE` is
  commented out in-tree (RTC is PMIC-serial in MTK BSP) — the physical
  address still needs the preloader's value. Reset above does *not*
  have this gap.
- **Charger:** this tree uses the **internal MT6332 SW charger**
  (`CONFIG_MTK_SWCHR_SUPPORT=y`; all external BQ options off). Cust
  current limits (Gionee): AC 1000 mA, USB 500 mA, CV-window
  4400–6500 mV. MT6332 charger regs: `CHR_CON0 0x8064` … `CON11 0x807A`
  (CV select), `CON10` current (mask `0x1F`). ⚠️ AINAOS device evidence
  (`power.md`) found an external **bq24192 @I2C2 0x6b** on the PureXL —
  sibling-board difference again; keep both paths documented, device
  evidence wins for PureXL.
- **AUXADC (unblocks #47 gap 2):** MT6332 ch0 = **BATSNS**, ch5 =
  VCHRIN, ch1 = ISENSE; data regs MT6331 `0x0700` / MT6332 `0x8800`
  (+2 per channel), **ready = bit15, value = bits[11:0]**; request
  regs `0x072C` / `0x885C` (`pmic_auxadc.c:119-127,292-320`). Fuel
  gauge: `FGADC_CON0 = 0x8C28` (MT6332). Divider/reference scaling
  still open (gap 3 in `power.md`).
- **VGP1 LDO (touch + panel rail):** MT6331 `DIGLDO_CON6 = 0x0554`
  holds `RG_VGP1_STBTD` bits[9:8] and `RG_VGP1_EN` bit10;
  `DIGLDO_CON19 = 0x056E` holds `RG_VGP1_VOSEL` bits[6:4] (+CAL
  bits[11:8]). VOSEL table (`pmic.c:4470-4478`): 0=1200, 1=1300,
  2=1500, 3=1800, 4=2000, **5=2800 (= VOL_DEFAULT)**, 6=3000, 7=3300 mV.
  `hwPowerOn()` (`mt_pm_ldo.c:52`) is refcounted: `vol_sel` then enable,
  **no built-in delay**; `set_rg_vgp1_stbtd` has **no callers** in this
  tree, so STBTD stays at its preloader-set default (datasheet value,
  not in tree). Consumer timing is in the drivers: touch wrapper waits
  10 ms, enables, then GT9xx reset (2 ms / ≥6 ms / int-sync, §Touch);
  panel `lcm_init` enables TPS65132 bias (EN GPIO high, 5 ms, regs
  `0x00/0x01 = 0x0E`), then RST 1→1 ms→0→10 ms→1→10 ms, then the init
  table. AINAOS's empirical enable (EN-bit RMW preserving LK's VOSEL/
  STBTD + 5 ms + `EN_STATUS(0x0112)` bit4 poll) is compatible — it
  inherits LK's 2.8 V vosel if LK set it; verify VOSEL=5 explicitly
  before relying on the rail voltage.

### Keypad (drivers/misc/mediatek/keypad/)

- KP `0x10010000` SPI162; 16-bit regs: `STA+0x00`, `MEM1-5+0x04..0x14`,
  `DEBOUNCE+0x18`, `SCAN_TIMING+0x1C`, `SEL+0x20`, `EN+0x24` — matches
  `hal/kpd_hal.S` offsets. 72-key decode: `keycode=(i<<4)+j`, 1=released
  (`kpd.c:403-425`). Debounce value + keymap live in `cust_kpd.h` —
  **absent** (generated); only power-key assignment survives in source.
- **Power key is PMIC, not matrix:** `KPD_PWRKEY_USE_PMIC=KPD_YES`,
  map `KEY_POWER` (Gionee `mtk_kpd.h:34-36`); PMIC long-press reset
  (two-key VOLUP+HOME, timeout code 1 = **11 s**) via `TOP_RST_MISC`
  bits 8/9/12-13 (`hal_kpd.c:431-453`). AINAOS's matrix-focus mapping
  is a UI choice; the physical power button events arrive via PMIC IRQ.
### Panel/DSI

- Defconfig (X2 Xtreme sibling) selects LCM
  `r63419_wqhd_truly_phantom_2k_cmd_ok`: 1440×2560, **dual DSI, CMD
  mode, 4 lanes, RGB888, PLL_CLOCK=423**, UFOE on, lane-swap on port1
  (`x2xtreme_defconfig:970,1099-1100`; driver `:390-446`).
- Same evidence hierarchy as touch: `input.md` records the PureXL stock
  panel as `gn_smd_s6e3ha0_wqhd` from device captures, so the R63419
  sequence is a sibling-panel reference, not a PureXL claim. Useful as
  DSI-register background either way.
- **fb_base trap:** the framebuffer address is not in DTS/kernel at all —
  LK injects `/chosen` `atag,videolfb-fb_base_h/l` (+vramSize/fps/lcmname)
  which `mtkfb.c` parses (default 0). AINAOS's LK-fb reuse already
  follows this; there is no fixed address to copy.

## 5. Applicability to AINAOS

- **Transfers directly:** register offsets, bitfields, init/clock/PHY
  sequences, panel register writes, PMIC register addresses (once the
  PWRAP transaction layer is understood).
- **Does not transfer:** Linux clk/regulator/GPIO abstractions, the
  `mt65xx` mach layer's runtime PM, and anything depending on the
  bootloader passing a ramdisk/devicetree (we boot from LK like a kernel
  image at `0x40080000`; no DTB handoff is assumed).
- All "confirmed" values above still need the usual #137 silicon
  confirmation before code pokes them (same rule as `power.md`).

## 6. Second-pass sweep (2026-12-14)

Items re-checked after the first extraction; recorded so nobody
re-derives (or guesses) them later:

- **DCT `codegen.dws` is present but not safely decodable.**
  `mach/mt6795/gionee6795_lwt_l1/dct/dct/codegen.dws` (32 KiB) holds 97
  named `GPIO_*` entries (incl. `GPIO_CTP_EINT_PIN`, `GPIO_CTP_RST_PIN`,
  UART/I2C/MSDC pins), but the per-record pin fields don't validate:
  the trailing u32 after each name gives e.g. MSDC0_DAT0=16 /
  MSDC0_CLK=15, which are not plausible eMMC pins, and short alias
  records (e.g. URXD2) use a different layout. **Do not guess pin
  numbers from this file** — regenerate with the DCT tool or measure on
  device. This closes the "generated headers absent" gap as
  *unrecoverable from this tree*, not merely unread.
- **RTC:** HAL writes go through `pwrap_write` (`rtc_write`), so
  power-off needs no MMIO base: unlock (`RTC_PROT` unlock1/2 +
  trigger), `RTC_BBPU = KEY|AUTO|PWREN` with bit2 clear, trigger
  (`mtk_rtc_hal.c:240-254`). `RTC_BASE = 0x8000` is commented out in
  `mt_rtc_hw.h:14` with no active definition in-tree — 0x8000 remains
  best-available for BBPU at PWRAP address `0x8000`, silicon-confirm.
- **Battery DOD tables** (`cust_battery_meter_table.h`, Gionee L1):
  per-temperature `{dod%, mV}` tables — T0 (−10 °C) spans 4161 mV at
  0% DOD to 3582 mV at 100% DOD. AINAOS's injected curve endpoints
  (4200/3000 mV) sit outside the kernel range; the table is a sibling
  reference for shape, not a PureXL calibration. NTC: 10k pull-up
  24 kΩ to 2.8 V (`RBAT_PULL_UP_R/VOLT`).
- **UART fractional divisor:** `UART_FRACDIV_L/M` at `+0x54/+0x58` and
  `UART_HIGHSPEED+0x24` exist for exact baud (input clock 26 MHz) —
  recorded in `uart.md`; relevant to #80-class divisor work.
- **EINTC map** recorded in `input.md` (STA/INTACK/MASK/SENS/POL/DBNC/
  DEINT offsets from `eint.h`) for the EINT6 touch wiring.

## 7. Device-tree repo (2026-12-14)

`lineageos-purexl-device-tree-968740a….zip` turned out to be the
**Allview X2 Xtreme LineageOS 14.1 device tree**
(`device/allview/x2xtreme`, README spec: MT6795, 3 GB RAM, 64 GB storage,
3450 mAh) — not a kernel-DTS repo, and not PureXL-specific. Extracts kept
in gitignored `reference/lineage-device-tree/` (BoardConfig.mk, device.mk,
ramdisk rc/fstab/ueventd, power_profile.xml, `appended.dtb` +
decompiled `shipped.dts`); ZIP deleted after verified copy. The
**appended DTB** in `prebuilt/kernel` (gzip zImage; FDT at offset
6434952, 27929 bytes) is richer than the kernel-tree DTS source — it was
built with the generated `cust_eint.dtsi` present — so it recovers
board assignments the kernel tree lacked:

- **EINTC assignments recovered (17):** ACCDET@0 (debounce 256000 µs),
  MSDC1_INS@1 (1000 µs), FINGER@3, WIFI@4, **TOUCH_PANEL@6**
  (`interrupts=<6 2>`, debounce 0 — matches `input.md`), EXT_BUCK_OC@7,
  ALS@8, SENSOR_HUB@9, MSE@12, MHALL@13 (256000 µs), IRQ_NFC@41,
  FOCUS_KEY@84 (50000 µs), NFC@98, GYRO@105, DSI_TE_1@107, TAKEN_KEY@124
  (50000 µs), MHL@134. Physical GPIO per EINT line still needs pinmux
  data (DCT), but line numbers/debounce/trigger are now firm.
- **I2C4 confirmed present** in shipped DTB (kernel-tree dtsi had it
  commented out): `def_speed=0x8C`, child `ak4375-codec@0x10` status ok.
- **Standalone USB0 IRQ = SPI 73 in the shipped DTB too** (`<0 0x49 8>`).
  The separate SSUSB/MU3D device interrupt is SPI 122, confirmed against
  TWRP's Linux IRQ 154 for the live UDC; see §11.
- **BoardConfig boot layout** (cross-checks AINAOS boot work):
  `BOARD_KERNEL_BASE=0x40078000`, kernel_offset `0x80000` → load
  `0x40080000` ✓; ramdisk_offset → `0x44000000` ✓ (matches DTS initrd);
  tags_offset → `0x4E000000`; second_offset → `0x40F00000` (= mkbootimg
  `SECOND_ADDR` ✓). Cmdline: `bootopt=64S3,32N2,64N2
  androidboot.selinux=permissive` (no console= — console from DTS
  chosen/defconfig as before). Partitions: boot/recovery 16 MiB, **cache
  424 MiB**, system ~2.8 GiB, userdata ~54.9 GiB, flash block 128 KiB.
- **Battery:** `power_profile.xml` says 3000 mAh; the README spec sheet
  says 3450 mAh (X2 Xtreme marketing) — internal inconsistency, recorded
  only; AINAOS's voltage curve doesn't depend on either.
- fstab confirms by-name layout on MSDC0 (system/userdata/cache/
  protect_f/protect_s), microSD on MSDC1, USB storage via USB3_XHCI;
  recovery uses the `mt_usb/musb-hdrc.0` gadget path (stock naming).

## 8. Vendor tree (2026-12-14)

`lineageos-purexl-vendor` is `vendor/allview/x2xtreme` as a full stock
system dump (1197 files, 365 MB: `bin/`, `lib/`, `lib64/`, `vendor/`,
`xbin/` binaries + `etc/firmware/`). The four `.mk` files are stubs
(`x2xtreme-vendor-blobs.mk` just copies whole dirs). AINAOS-relevant
content is the **firmware inventory** only; the Android binaries are
dead weight for bare metal. Extracts kept in gitignored
`reference/lineage-vendor/` (15 files, 455 KB: the `.mk` stubs +
`etc/firmware/` minus modem/DSP images below); source tree deleted,
pristine ZIP left in Downloads.

- `etc/` contains **only** `firmware/` (no audio/sensor XMLs here —
  those live in the device tree's `configs/`):
  - `modem_1_lwg_n.img` (9.2 MB) + `dsp_1_lwg_n.bin` (1.3 MB) +
    `catcher_filter_1_lwg_n.bin` — modem LWG (LTE/WCDMA/GSM) set;
    **not copied** (modem is out of scope, #64).
  - `md32_d.bin` / `md32_p.bin` (6 / 10.6 KB) — MD32/SCP DSP firmware;
    copied (may matter if SCP bring-up is ever attempted; cf. §2 SCP).
  - MT6630 connectivity: `mt6630_patch_e1_hdr.bin`, `e2`, `e3_0`, `e3_1`
    + `WIFI_RAM_CODE_MT6630` (234 KB) + `WMT.cfg`/`WMT_SOC.cfg`/
    `mt6630_ant_m1.cfg` — copied. Patch revisions e1–e3 present tells
    us the combo chip steppings in the wild (#61 WiFi, far future).
- **No touch firmware file** anywhere in the tree — consistent with
  Synaptics DSX firmware residing in the touch controller itself
  (`input.md`); nothing to copy for #45.
- Sensor daemons in `bin/` cross-confirm kernel board sensors:
  `akmd8963`/`akmd8975` (AKM magnetometer, matches `akm8963-new` in
  board config), `bmm050d` (Bosch baro/compass), `ami304d` (ALS).
  `lib/hw` is the standard MTK HAL set (`sensors.mt6795.so`,
  `camera.mt6795.so`, `gps.mt6795.so`, `gralloc`, `hwcomposer`).
- No `ak4375`/`synaptics` text configs in this tree (audio config XMLs
  are in the device tree's `configs/audio/`); the AK4375 codec identity
  already rests on the DTB child node (§7) + `input.md` I2C4 note.

## 9. Factory init scripts (2026-12-14)

`factory_init.project.rc` (device-pulled, 86 lines) + the Lineage
`init.project.rc` variant + a sweep of the 1359-line `init.mt6795.rc` are
documented exhaustively in **`docs/hardware/factory-init.md`**: MT6630
connectivity over UART2/STP (char majors, launcher mode), six camera-AF
candidates, `/dev/fpc1020`, DRV2605 vibrator, `tpd_setting` touch params,
charger-mode MD32 boot, and the full service/node inventory. The device
variant is preserved at `reference/lineage-device-tree/factory_init.project.rc`.

## 10. TWRP recovery images (2026-12-14)

`STUFF/IMGs/twrp-3.1.0-0-x2xtreme.img` (and the identical-layout
`lineage-recovery.img`) mined offline: gzip zImage at page 1 (no
embedded ikconfig), appended DTB at offset 6437000 (27929 bytes —
byte-size identical to the Lineage prebuilt DTB in §7). Kernel strings
confirm the touch stack (§Touch, `input.md`): Gionee `gn_s3718`
Synaptics DSX driver (`synaptics_dsx_i2c/fw_update/rmi_dev/
test_reporting`), F01/F11/F12/F54 handlers, `config_id` probe print.
The sibling `synaptics/` driver dir was copied from the kernel ZIP into
`reference/lineage-kernel/drivers/input/touchscreen/mediatek/synaptics/`
(260 KB incl. `tpd_custom_synaptics.h` with `TPD_I2C_ADDR 0x20`);
`gn_s3718` itself is not in that ZIP. `twrp-3.2.1-0-twrp.img` uses a
different layout (ramdisk-first) and was not mined.

## 11. Stock DTB extraction — USB nodes and IRQs (2026-12-14)

Extracted the appended DTB from the Blu Pure XL stock ROM `boot.img`
(`STUFF/ROMS/Blu_Pure_XL_Stock_Rom.zip`; `STUFF/ROMS/stock-boot-extracted.img`
is the identical file, md5 `114681a2…`). Header: pagesize 2048,
kernel_addr `0x40080000`, ramdisk_addr `0x44000000`, kernel_size
6462881. FDT at offset 6437000, 27929 bytes, md5 `f4d5136b…` —
**byte-identical to the Lineage prebuilt DTB** in
`reference/lineage-device-tree/appended.dtb` (and to the TWRP 3.1.0
DTB): the same gionee6795_lwt_l1 build ships in all three images, so
this confirms the family DTB rather than a PureXL-unique one. Contents
match §2/§7 (memory `0x1E800000`, chosen ttyMT0 bootargs, EINTC
children, I2C4+AK4375).

The standalone USB0 MUSB node uses SPI **73** (`interrupts = <0 0x49
0x08>`). The distinct SSUSB/MU3D node at `0x11270000` names the MUSB
device interrupt as SPI **122** and xHCI as SPI **123**. On the device,
TWRP binds `musb-mtu3d` at `11270000.USB3`, exposes its `musb-hdrc` child
as the UDC, and reports Linux IRQ **154** for `GIC musb-hdrc`; that is
the normal Linux mapping of GIC SPI 122 (`122 + 32`). The previously
reported “SPI 154” mixed a Linux IRQ number with a GIC SPI number. For
the cable-facing gadget, wire the MU3D SPI 122 path; SPI 73 belongs only
to the separate USB0 block.
