# Stock-driver reverse engineering — morluto/rea (#119)

**Tooling:** [morluto/rea](https://github.com/morluto/rea/) (Reverse Engineer Anything), used with Ghidra/Hopper/IDA and Frida/CLI analysis against captured stock artifacts:
`backups/stock-20261130/`, `reference/firmware/` (`boot.img`, `lk.bin`, scatter), `blu-xl/docs/reference/` (vendor HAL blobs), `reference/lineage-kernel/` (Linux 3.10.104 BSP tree for MT6795 / gionee6795_lwt_l1).
**Issue:** #119
**Status:** gated — see "Gating" below.

---

## Gating (read first)

#119 is labeled **priority/post-demo** and **needs-hardware**. `docs/archive/PLAN-2026-11-28.md` §3.2/§4 is explicit:

> Do **not** start this until AINAOS boots on the BLU Pure XL, runs the background LLM daemon, and loads the GUI + Harness demo.

Device actions (flashing, ADB writes, register captures, logic-analyser traces) are the user's #137 hardware track — the assistant never touches the device and never flashes `preloader`. **No hardware-dependent REA is performed in this slice.** Everything below is desk research from artifacts already in the repo; each subsystem entry records what is already confirmed, what is missing, and exactly what a hardware session would need to produce. The REA work itself starts when the post-demo gate opens.

---

## Evidence already in the repo (no hardware needed)

| Artifact | Location | What it gives |
|---|---|---|
| Stock runtime read-only captures | `docs/hardware/stock-runtime/` | `/proc/cmdline`, `/proc/iomem`, `/proc/interrupts`, `/proc/bus/input/devices`, I2C bus map, framebuffer geometry, build/kernel identity (2026-12-03 + 2026-12-11 re-verification) |
| Stock `boot.img` DTB extract | `reference/firmware/boot.img` (offset `0x624511`, size `0x6D19`, binary **not committed**) | Decompiled DTS: display nodes, EINT assignments, I2C bus/address nodes, CCCI DMA node |
| `lk.bin` (271,128 B) | `STUFF/ROMS/Gionee_E8_0301_T5391.zip` / `reference/firmware/` (gitignored local copy) | LCM driver name string (`gn_smd_s6e3ha0_wqhd` at fileoff `0xB9B1B8`), fastboot entry, framebuffer handoff symbols |
| LineageOS kernel tree | `reference/lineage-kernel/` (356 files, gitignored local copy; Downloads zip deleted after copy) | PWRAP/AUXADC maps, PMIC MT6331+MT6332 identity, I2C clock (17062 kHz), USB PHY/PERICFG, EINTC register map, defconfig selections |
| Factory + project init scripts | `reference/lineage-device-tree/` (factory_init variants, `init.mt6795.rc`) | Complete hardware node inventory: MT6630 STTP over UART2, FPC1020 `/dev/fpc1020`, camera AF candidates, sensor daemons, DRV2605 vibrator, AK4375 on I2C4, charger-mode MD32 boot |
| Stock TWRP 3.1.0 | `STUFF/IMGs/twrp-3.1.0-0-x2xtreme.img` (mined offline) | Synaptics `gn_s3718` DSX driver bound; `config_id`/FW version line not yet captured |

Key corrected facts already recorded (do not re-derive):
- Panel: Samsung S6E3HA0, `gn_smd_s6e3ha0_wqhd`, DSI command mode, 1440×2560 (`docs/hardware/s6e3ha0-init.md`, `panel-init.md`, `mt6795-dsi-init.md`)
- PMIC: MT6331 + MT6332 (not MT6397) — `lineage-kernel.md` §3.4
- Touch: Synaptics DSX RMI4 @ I2C2 `0x20`, primary; Goodix GT9xx kernel-defconfig fallback only (`docs/hardware/input.md`)
- Touch GPIOs: reset = GPIO102, power = VGP1 3.0 V + GPIO90, INT = EINT6/GPIO6 (`input.md`)
- USB0: MUSB HDRC at `0x11200000`, IRQ SPI 73 (not 154), PERICFG `0x10003000` bit10 gate (`docs/hardware/usb-scoping.md`, `usb-phase3-blocker.md`)
- eMMC: MSDC0 `0x11230000`; partition table per `device/blu-pure-xl/scatter.txt` (boot at `0x1D20000`, 16 MB)
- RAM: 3 GB nominal, System RAM `0x40000000–0xEBFFFFFF` visible (`stock-runtime.md`)

---

## Subsystem plan (from #119's target list)

Each row: current evidence state, what a REA/hardware session would produce, gate status. Issue acceptance: each shipped subsystem → one `docs/hardware/` note citing exact offsets/evidence.

| Subsystem | Target chip/block | Evidence state | Missing / hardware-session need | Gate |
|---|---|---|---|---|
| Display | S6E3HA0, DSI0 `0x1401B000`/MIPI_TX0 `0x10215000` | **Confirmed:** panel identity, init-command sequence recovered from stock kernel LCM driver (`s6e3ha0-init.md`), DISPSYS register map from DTB. DSI host/PHY programming not yet implemented. | Framebuffer base `fb_base` unknown (tracked by #17); DSI command-queue programming + TE (EINT 107) + backlight PWM. | Demo path — partially done; post-demo refinement via #119 REA of `lk.bin` LCM driver |
| Touch | Synaptics DSX RMI4 @ I2C2 `0x20` | **Confirmed:** controller, bus/address, INT EINT6/GPIO6, reset GPIO102, power VGP1+GPIO90, F01/F11 PDT layout, hardware-verified on device 2026-12-14 (`input.md`). | EINT6 interrupt-driven input (polled works), F12 multi-touch beyond finger 0, live `config_id`/FW version. | #45 done; #119 refines only if needed post-demo |
| Fingerprint | FPC1020, `/dev/fpc1020`, EINT FINGER@3 | **Confirmed:** node present (Lineage variant only), EINT FINGER@3 per `lineage-kernel.md` §7. | SPI controller/CS, reset/IRQ GPIO pin numbers, init/capture protocol, TEE boundary (`tee1`/`tee2` vs normal-world SPI). | **Post-demo (#116)** — no work yet |
| Camera | IMX214 main (MIPI raw), 8 MP front TBD | **Confirmed:** sensor identity, rails (VCAM_IO/A/D/AF), MCLK, reset sequence, SENINF `0x15008000`/ISP `0x15000000`/CSI `0x10217000` (`camera-feasibility.md`). | GPIO pin numbers for CMRST/CMPDN (DCT/cust_gpio_usage.h), front-sensor identity, SENINF raw-output mode, ISP tuning tables (proprietary userspace). | **Post-demo (#66)** — NO-GO for v1, probe milestone GO |
| WiFi + BT | MT6630 combo via UART2 STP/WMT | **Confirmed:** architecture from factory init (`factory-init.md` §1): UART2 `0x11004000` carries STP, char majors 190–193/153, `6620_launcher -m 4`, firmware dir match. | WMT/STP power-on sequence, firmware load (`WIFI_RAM_CODE_MT6630`, `WMT.cfg`), SDIO transport for WiFi, 802.11 command interface, Bluetooth HCI. | **Post-demo (#61/#63)** — no work yet |
| Cellular / Phone | CCCI / MDCLDMA / AP_CCIF0 | **Confirmed:** DMA register bases `0x200F0000`/`0x200E0000` + `0x1020A000`, md_smem_size 0x200000, `/sys/kernel/ccci/` exists; reserved RAM range unknown (`stock-runtime.md` §Modem/CCCI). | Shared-memory carve-out address, modem boot handshake, AT/voice/SMS channel, MD32 firmware (`md32_d/p.bin`). | **Post-demo** — no work yet |
| Audio | AK4375 on I2C4 `0x10` + `0x11220000` | **Confirmed:** codec + bus from `stock-runtime.md` I2C map; I2C4 `def_speed` 0x8C (BLU-specific). | Codec register map, I2S clocking, speaker/headphone routing, PMIC audio LDOs. | **Post-demo** — no work yet |
| Sensors | accel/gyro/prox/compass (daemons: `msensord`, `akmd*`, `bmm*`, `qmc5983d`, `mpud6050`, …) | **Confirmed:** sysfs classes and daemon list from `factory-init.md` §4; only the fitted chip binds at runtime. | Per-chip I2C addresses, register maps, calibration, interrupt wiring. | **Post-demo** — no work yet |
| PMIC | MT6331 + MT6332 | **Confirmed:** PWRAP window at `0x1000D000`, BATSNS AUXADC formula `mv = raw·2·3200/4096`, reset registers (`0x0168`/`0x80C4`), RTC BBPU power-off path (`power.md`). | Silicon confirmation of PWRAP sequence and AUXADC channel; FGADC scaling; percentage curve vs stock. | #47 open — paper done, silicon pending |
| Keypad | KEYPAD `0x10010000`, KP rows | **Confirmed:** base address from `docs/archive/PLAN-2026-11-28.md` §2.5 MMIO map. | RST/KP row pin numbers, keymap (`cust_kpd.h` absent — DCT-generated), debounce. | **Post-demo** — no work yet (pinmux/GPIO numbers need DCT regen or live debugfs/probing) |

---

## Where #119 notes land

Per the issue acceptance, each reversed subsystem produces a hardware note in `docs/hardware/` citing exact offsets/evidence from `lk.bin`, stock kernel, or vendor HALs. Current map:

| Subsystem | Existing doc | #119 note needed? |
|---|---|---|
| Display / panel / DSI | `panel-init.md`, `s6e3ha0-init.md`, `mt6795-dsi-init.md` | refinement only |
| Touch | `input.md` | refinement only |
| Fingerprint | (none yet) | **yes** — `docs/hardware/fingerprint.md` |
| Camera | `camera-feasibility.md` | exists (NO-GO v1 / probe GO) |
| WiFi + BT | (none yet — connectivity architecture in `factory-init.md` §1) | **yes** — `docs/hardware/wifi-bt.md` |
| Cellular / Phone | (none yet — bases in `stock-runtime.md` §Modem/CCCI) | **yes** — `docs/hardware/ccci.md` |
| Audio | (none yet — AK4375 I2C4 `0x10` in `stock-runtime.md`) | **yes** — `docs/hardware/audio.md` |
| Sensors | (none yet — daemon list in `factory-init.md` §4) | **yes** — `docs/hardware/sensors.md` |
| PMIC | `power.md` | exists (silicon confirmation pending) |
| Keypad | (none yet — base in `docs/archive/PLAN-2026-11-28.md` §2.5) | **yes** — `docs/hardware/keypad.md` |

The five skeleton notes below record what is already known and what a hardware session must add; they are **not** REA findings and carry no binary evidence yet.

---

## REA method (for when the gate opens)

Following the issue: run morluto/rea with Ghidra/Hopper/IDA + Frida/CLI against the captured stock artifacts:

1. **lk.bin:** disassemble the `gn_smd_s6e3ha0_wqhd` LCM driver (`lcm_init`, panel power/GPIO/DSI sequence) and the touch probe (`synaptics_rmi4_probe` — GPIO102/GPIO90/VGP1 sequence already partially recovered 2026-12-14). Confirm framebuffer base `fb_base` and the DSI command-queue packet format.
2. **Stock kernel Image (`boot.img`):** extract `pmic_auxadc.c`, `mtk_wdt.c`, `mt_rtc_hal.c`, `camera_isp.c`, `kd_camera_hw.c`, `imu`/`synaptics` drivers; confirm register maps against the DTB.
3. **Vendor HAL blobs** (`blu-xl/docs/reference/libcam*.so`, etc.): Frida/CLI tracing on a booted stock system to capture real register write sequences (read-only — no device writes by the assistant).
4. **Each confirmed sequence** → one `docs/hardware/` note with `file:line` citations, then a matching AINAOS driver stub gated behind the GUI Harness capability registry.

---

## Next step when the gate opens

Once AINAOS boots on the BLU Pure XL with the background LLM and GUI + Harness demo (post-demo milestone), and a hardware session is available on the #137 track:

1. Pick the cheapest de-risking subsystem first: **fingerprint** (single SPI device, EINT FINGER@3) or **keypad** (register base known, only pinmux missing).
2. Capture real register traces on-device (user's track), disassemble the matching stock driver, write the `docs/hardware/` note with exact offsets/evidence.
3. Implement the AINAOS driver stub behind the capability registry; verify against the trace.
