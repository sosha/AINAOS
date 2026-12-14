# Factory / project init scripts — hardware inventory (2026-12-14)

**Sources:**
- `factory_init.project.rc` (Downloads, 86 lines, md5 `75b34ee6…`) — device-pulled
  variant; preserved at `reference/lineage-device-tree/factory_init.project.rc`.
- `init.project.rc` (LineageOS device tree, 140 lines) — the sibling variant in
  `reference/lineage-device-tree/ramdisk/init.project.rc`.
- `init.mt6795.rc` (1359 lines, same ramdisk dir) — swept for hardware services/nodes.

These are Android `init` scripts: they name device nodes, permissions, modules
and services. They contain **no register programming** — but they are a complete
inventory of the hardware the stock system talks to, which is exactly the list
AINAOS has to grow into. Everything below is quoted from the files; line refs
are to the Downloads variant unless noted.

---

## 1. Connectivity subsystem (MT6630 combo via UART2/WMT/STP)

The factory file's entire content is connectivity bring-up. Architecture:
**UART2 (`/dev/ttyMT2`, base `0x11004000`) carries the STP protocol** to the
MT6630 combo chip (BT/FM/GPS/WiFi share it via WMT), loaded by a single
launcher daemon.

| Item | Value | Source |
|------|-------|--------|
| Connectivity UART | `/dev/ttyMT2` (UART2), 0660 system:system | factory:6-8 |
| WMT detect module | `insmod /system/lib/modules/mtk_wmt_detect.ko` (active in device variant; the whole STP module set is commented out in the Lineage variant: `mtk_hif_sdio`, `mtk_stp_wmt/uart/gps/bt`, `mtk_fm_drv`, `mtk_wmt_wifi`, `wlan_mt`) | factory:10; lineage:20-93 |
| Char nodes (created with `mknod`) | `stpwmt` c190 (WMT), `stpgps` c191 (GPS), `stpbt` c192 (BT), `wmtWifi` c153 (WiFi), `fm` c193 (FM radio) | factory:12-22,61-63 |
| BT 3.0 HS AMP | `/dev/ampc0` c151 (Lineage variant only) | lineage:96-98 |
| ANT+ | `/dev/stpant` 0660 ant:radio (Lineage variant only) | lineage:87-89 |
| Launcher service | `66xx_launcher /system/bin/6620_launcher -m 4 -p /system/etc/firmware/` (user system; mode 4 = STP/UART+SDIO combo mode; firmware dir matches vendor extracts) | factory:80-83 |
| Detect service | `wmt_loader` oneshot root (`class core` in Lineage variant) | factory:75-78 |
| GPS control | `/sys/class/gpsdrv/gps/{pwrctl,suspend,state,pwrsave,status}` → gps:gps | factory:47-51 |
| WiFi state dirs | `/data/misc/wifi{,/sockets}`, `/data/misc/wpa_supplicant` (0770 wifi:wifi) | factory:54-58 |

AINAOS mapping: UART2's role is now pinned (connectivity STP, sibling to the
#61 WiFi / #63 BT items). Nothing here is needed for the demo path.

## 2. Camera autofocus actuators (candidate nodes)

All six nodes are chown/chmod'd unconditionally — they're the AF driver
candidates the BSP supports; exactly one is physically fitted per SKU:

| Node | Chip (by driver name) |
|------|----------------------|
| `/dev/GAF001AF` | GAF001 |
| `/dev/DW9714AF` | Dongbu DW9714 |
| `/dev/AD5820AF` | Analog Devices AD5820 |
| `/dev/BU64745GWZAF` | Rohm BU64745GWZ |
| `/dev/LC898212AF` | Sanyo LC898212 |
| `/dev/LC898122AF` | Sanyo LC898122 |

Plus `/dev/FM50AF` in `init.mt6795.rc` (another AF candidate). Camera ISP
nodes from the big init file: `/dev/camera-isp`, `/dev/camera-sysram`,
`/dev/camera-pipemgr`, `/dev/camera-fdvt`, `/dev/kd_camera_hw`,
`/dev/kd_camera_hw_bus2` (the I2C2 `0x7f` seen in AINAOS scans),
`/dev/kd_camera_flashlight`, `/dev/CAM_CAL_DRV` (EEPROM calibration).

## 3. Fingerprint

`/dev/fpc1020` chmod 0664 — **FPC1020 fingerprint reader present** (Lineage
variant only, lineage:65-67). Confirms #116's target chip on this board.
51/41-byte SPI device in the FPC family; EINT assignment FINGER@3 per
`lineage-kernel.md` §7.

## 4. `init.mt6795.rc` hardware sweep (1359 lines)

### Charger mode (`on charger`, line 46)
Mounts `/system`, starts `fuelgauged`, `kpoc_charger`, `servicemanager`, and
**boots MD32**: `write /sys/class/misc/md32/md32_boot 1` (+ `/dev/md32`
0440). So the SCP/MD32 firmware (`md32_d/p.bin` from the vendor tree) is
loaded even in offline-charge mode.

### Touch (`#45`)
- `/dev/touch` chmod is **commented out** (line 195) — node exists, permissions
  come from ueventd instead.
- `/sys/module/tpd_setting/parameters/`: `tpd_calmat` (calibration matrix),
  `tpd_mode`, `tpd_em_debounce_time`, `tpd_em_debounce_time0/1` — the MTK TPD
  framework's runtime-tunable touch parameters. The calibration matrix is a
  module param, not a DT property (cf. `TPD_CALIBRATION_MATRIX` in the GT9xx
  header, §Touch in `lineage-kernel.md`).

### Sensors (services + misc classes)
- Misc sysfs classes: `/sys/class/misc/m_gyro_misc/{gyroenablenodata,gyroactive,
  gyrodelay,gyrobatch,gyroflush}`, `m_alsps_misc/{als,ps}{active,delay,batch,
  flush}`; nodes `/dev/gyroscope`, `/dev/gsensor`, `/dev/msensor`,
  `/dev/hwmsensor`, `/dev/als_ps`, `/dev/aal_als`.
- Daemons (one per candidate chip, only the fitted one binds):
  `msensord`, `s62xd`, `ami304d`, `memsicd`, `memsicd3416x`, `akmd8975`,
  `akmd8963`, `akmd09911`, `bmm050d`, `bmm056d`, `mc6420d`, `qmc5983d`,
  `orientationd`, `geomagneticd`, `mc64xxd`, `mpud6050`, `AcdApiDaemon`.

### Vibrator / LEDs / GPIO
- **Vibrator chip named: TI DRV2605** — `#VIBRATOR DRV2605`, `/dev/drv2605`
  root:system (line 489-491). Relevant to #18 (LED/vibrator panic codes).
- Backlight LED class: `/sys/class/leds/lcd-backlight/{brightness,duty,div,
  trigger}`.
- `/dev/mtgpio` 0664 (GPIO char device); `/proc/mcdi/sodi_en` (SPM SODI
  sleep-state enable).

### Power / thermal services
`fuelgauged`, `batterywarning`, `kpoc_charger` (offline charging),
`sbchk`, `thermal_manager`, `thermal`, `thermald`, `poad`. `/proc/smb/
ScreenComm` (Lineage project rc) is the smart-battery comm proc node.

### GPU / display / media nodes
`/dev/mali`, `pvrsrvctl --no-module --start` service, `/dev/graphics/fb0`,
`/dev/mtkfb_vsync`, `/dev/ion`, `/dev/mt-mdp`, `/dev/mtk_jpeg`, `/dev/Vcodec`,
`/dev/MJC`, `/dev/MATV`, `/dev/mtk_disp_mgr`, `/dev/MTK_SMI`, `/dev/pmem_
multimedia`, `/dev/hdmitx`, `/dev/TV-out`, `pq` + `aal` services (picture
quality / adaptive ALS backlight), `/dev/mt_otg_test` (USB OTG test node).

### Modem / misc
`md_ctrl` start/stop_modem services, `ccci` loggers (`mdlogger`,
`dualmdlogger`, `emdlogger1/2/5/6`), `nvram_daemon`/`NvRAMAgent`,
`atci_service`/`atcid`, `audio-daemon`, `MtkCodecService`, `mobile_log_d`,
`bootlogoupdater`, `/dev/rtc0`, `/dev/md32`, `/dev/fm` (FM radio), `/dev/radio`.

### Partitions named by full path
`mtk-msdc.0/11230000.MSDC0/by-name/{boot,recovery,system,userdata,cache?,frp,
nvram,para,proinfo,seccfg,secro}` — matches `emmc-layout.md`; `protect_f/
protect_s` appear in fstab (see `lineage-kernel.md` §7).

## 5. What is NOT in these files

- **No touch/panel/charger register programming** — init scripts only chown
  nodes and start daemons. Touch register protocol still comes from
  `input.md` + the BSP drivers (`lineage-kernel.md` §4).
- **No GPIO numbers** anywhere (no `gpio` writes except the `/dev/mtgpio`
  node itself) — RST/INT pinmux remains DCT/device territory.
- **No `insmod` activity** beyond connectivity (vendor modules are commented
  out; everything else is built-in) — `m4u.ko`/`mjc_kernel_driver.ko` lines
  are commented too.
- The two project-rc variants differ mainly in module loading (device variant
  insmods `mtk_wmt_detect.ko` and creates STP nodes actively; Lineage variant
  comments them out in favour of the single 6620 launcher) and in the
  Lineage-only additions (`/dev/fpc1020`, `/dev/stpant`, `/dev/ampc0`,
  `/proc/smb/ScreenComm`, USB-OTG fuse service).

## 6. AINAOS relevance map

| Area | Issues | What this file pins down |
|------|--------|--------------------------|
| Connectivity (UART2 STP/WMT) | #61–#63 | ttyMT2 role, STP char majors 190–193/153, launcher `-m 4` mode |
| Touch | #45 | `/dev/touch` node, `tpd_setting` params (calmat/debounce/mode) |
| Vibrator | #18 | **DRV2605** chip + `/dev/drv2605` node |
| Fingerprint | #116 | `/dev/fpc1020` present; EINT FINGER@3 |
| Camera AF | #66 | 7 candidate AF chips named |
| Power/thermal | #47 | fuelgauged/kpoc services; charger-mode MD32 boot |
| USB OTG | #58/#106 | `/dev/mt_otg_test`; recovery musb-hdrc gadget path (§7) |

---

## 7. `factory_init.rc` (Downloads) — mostly duplicate, few unique bits

`C:\Users\user\Downloads\factory_init.rc` (483 lines, md5 `a6534bde…`;
preserved at `reference/lineage-device-tree/factory_init.rc`) is the
AOSP-core `init.rc` from a factory/eng build with MTK additions — imports
`init.environrc`/`init.ssd.rc`/`init.no_ssd.rc`/`init.ssd_nomuser.rc`/
`init.fon.rc`/`init.trustonic.rc`, `mount_all /fstab.mt6795`, by-name
chmod/chown for `proinfo/nvram/para/boot/recovery/secro/seccfg`. Versus
`init.mt6795.rc` (§4) it is **mostly a subset** (the MTK hardware services
— sensors, thermal, fuel gauge — live in `init.mt6795.rc`, not here).
Unique to this file:

- **Factory-mode trigger:** `on property:sys.mtk.no.factoryimage=1 →
  start factory_no_image` (`/system/bin/factory`); `=0 →
  factory_with_image` (`/sbin/factory`). The factory-test binary itself
  is not in any tree we hold.
- **`mmc_ffu` service** (`/system/bin/sh /system/bin/mmc_ffu`, oneshot) —
  Gionee eMMC firmware-update hook; script not in tree.
- **Modem daemons:** `ccci_fsd`, `ccci_mdinit` (vs `md_ctrl` in the big file).
- **USB ACM gadget:** `/sys/class/android_usb/android0/f_acm/instances` —
  the factory build exposes a CDC-ACM function (`f_acm`), a useful
  precedent for #58's gadget work (though AOSP gadgetd, not bare metal).
- Stale MT6516-era nodes (`/dev/mt6516-IDP`, `mt6516-isp`, `mt6516_jpeg`,
  `mt9p012`) — cruft, ignore. `insmod ccci_plat.ko/ccci.ko/m4u.ko` all
  commented out.

Verdict: keep for the factory-trigger/`mmc_ffu`/`f_acm` facts; the
hardware inventory proper remains §1–§6 above.

Full-tail additions (lines 121–483 swept 2026-12-14): charger-mode
`sys.boot_from_charger_mode` trigger, `vold.decrypt` chain,
`ro.debuggable=1` console service, and the USB config triggers:

- `ro.boot.usbconfig=0`: gadget VID **0x271D** (Gionee), PID 0x0005,
  functions `mass_storage,adb,acm`, `f_acm/instances=1`, then `adbd`.
- `ro.boot.usbconfig=1`: **ACM-only**: VID **0x0E8D** (MediaTek),
  PID 0x2007, functions `acm`, `bDeviceClass=02` (CDC). Stock precedent
  for #58: factory firmware boots as a pure CDC-ACM serial device with
  MTK's VID/PID (AINAOS currently uses pid.codes 1209:0001).
- `exec /system/etc/partition_permission.sh` (line 216, script not in
  tree); `write /sys/class/misc/md32/md32_boot` also present here
  (charger-mode MD32 boot, cf. §4). Everything else in the tail is
  generic AOSP (decrypt/powerctl/scheduler tunables) — no further
  hardware content.
