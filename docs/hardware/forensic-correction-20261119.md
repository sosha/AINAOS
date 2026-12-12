# BLU Pure XL — Forensic Correction and Evidence Validation Pass

**Date:** November 19, 2026  
**Device:** BLU Pure XL (MT6795, Android 7.1.2 stock)  
**Scope:** Read-only forensic reconciliation. No kernel source, device tree, defconfig, vendor file, build script, partition, regulator, GPIO, PMIC, I²C or touchscreen state was modified. No build or flash was performed.

**Boundary convention used throughout:** ranges written `[start, end)` are inclusive of `start` and exclusive of `end`; the last byte is `end - 1`. File offsets are absolute byte offsets from the start of the named file.

---

## 1. Executive Summary of Corrections

The prior report contained several material errors. The most important corrections are:

1. **The zImage is one gzip member followed by an appended DTB — not two gzip members.**  
   The gzip member occupies `[0x000000, 0x624FC3)`; the gzip trailer occupies `[0x624FBB, 0x624FC3)`; the appended DTB occupies `[0x624FC3, 0x62BCDC)`. There is no overlap.

2. **The two decompressed-kernel SHA-256 values were conflated.**  
   `fd9d77ee…` is the SHA-256 of the **compressed** zImage file. `b8854bf4…` is the SHA-256 of the **decompressed** kernel Image.

3. **The decompressed image does not contain the modern ARM64 magic at offset 0x38.**  
   The bytes at 0x38 are `f7 03 00 aa` (code), not `41 52 4d 64` (`"ARM\x64"`). `text_offset` is `0x80000`; `image_size` is `0`. This is a legacy/pre-3.17 arm64 Image header, not a modern ARM64 Image header with magic.

4. **The static DTB memory node does not describe runtime RAM.**  
   The DTB `memory@00000000` node is `reg = <0x00 0x40000000 0x00 0x1e800000>` — start `0x40000000`, size `0x1e800000` (511,705,088 bytes = 488 MiB). Runtime `/proc/meminfo` reports `MemTotal: 2775776 kB` (≈2.65 GiB). The bootloader patches/augments the runtime memory description; the static DTB is not authoritative for installed RAM.

5. **CPU enable-method is `mt-boot`, not `hmt-boot`.**  
   All eight CPU nodes use `enable-method = "mt-boot"`.

6. **EINT 6 is not GPIO 6, and the physical GPIO for the touch interrupt is not established.**  
   The DTB declares an EINT configuration node `TOUCH_PANEL@6` under the EINTC controller. That is an EINT line number, not a GPIO number. The live input `phys` attribute (`synaptics_dsx_i2c/input0`) is not GPIO evidence.

7. **No loadable kernel modules exist on the device.**  
   There is no `/system/lib/modules`, `/vendor/lib/modules` or `/odm/lib/modules`; a search found zero `.ko` files; `/proc/modules` does not exist; the relevant drivers have no `module` sysfs link. The touch, PMIC and AK4375 drivers are built into the kernel. The ramdisk's normal-boot `insmod` lines for `m4u.ko` and `mjc_kernel_driver.ko` are commented out; the uncommented `insmod` lines are confined to meta/factory init scripts.

8. **The touch driver is not the Allview `synaptics/` variant.**  
   The stock BLU kernel embeds source paths for `drivers/input/touchscreen/mediatek/gn_s3718/synaptics_dsx_i2c.c`. The Allview tree does not contain `gn_s3718`; it contains a different `synaptics/` board integration. Runtime driver name/address match, but source-level identity is not established.

9. **The stock kernel does contain and use the Samsung S6E3HA0 panel driver.**  
   Runtime `/sys/kernel/debug/mtkfb` reports `LCM Driver=[gn_smd_s6e3ha0_wqhd]`, 1440×2560, DSI. The driver is absent from the Allview source tree.

10. **AK4375 is more than an unbound codec driver.**  
    The I²C device `4-0010` is bound to `ak4375`, and the ASoC card exposes `ak4375-AIF1-0` as a DAI link (`/proc/asound/pcm`; debugfs `asoc/codecs` and `asoc/dais`). Codec binding and DAI-link integration are confirmed. Audio routing and working playback/capture remain unverified.

11. **The live power/IRQ evidence was captured while the device was asleep.**  
    `mWakefulness=Asleep`, `Display Power: state=OFF`, backlight `0`. The observed `LDO_VGP1_STATUS=0`, `attp_state=0`, `tp_status=0`, and the absence of an EINT6 line in `/proc/interrupts` are asleep-state observations. They do not establish active-state regulator or interrupt behavior.

12. **The boot backup is only partial.**  
    The extracted boot components are preserved and checksummed, but a complete `boot-original.img` is not present in the searched location. Recovery, NVRAM, PROTECT1/2 and SECRO images were not found. Rollback is therefore not verified.

---

## 2. Corrected zImage Forensic Analysis

### 2.1 Byte-exact file layout

File: `/home/user/android/purexl-original-boot/boot-original.img-zImage`

| Item | Value |
|---|---|
| Total file size | **6,470,876 bytes** (`0x62BCDC`) |
| File SHA-256 | **`fd9d77ee313ba019b99ac92d640cf0d543fe71f26f7e17a56d88f97446c0540b`** |
| Gzip members | **1** |
| Gzip member range | `[0x000000, 0x624FC3)` — length `6,442,947` bytes; last byte `0x624FC2` |
| Gzip trailer range | `[0x624FBB, 0x624FC3)` — exactly 8 bytes |
| Trailer bytes | `19 7b 9a 23 24 00 e3 00` |
| CRC32 (stored) | **`0x239A7B19`** |
| CRC32 (calculated over decompressed output) | **`0x239A7B19`** — match |
| ISIZE (stored) | **`14,876,708`** (`0xE30024`) |
| Decompressed size | **14,876,708 bytes** (`0xE30024`) — matches ISIZE |
| Decompressed SHA-256 | **`b8854bf4a72407490336e7533444459011cbedf0144a8f7c84770d712143b821`** |
| Appended DTB range | `[0x624FC3, 0x62BCDC)` — length `27,929` bytes (`0x6D19`); last byte `0x62BCDB` |
| DTB SHA-256 | **`4e47a0bcb5a000afc66cd78a3dade99fb7dc0747a0010b4bf8e6c23ef2b56519`** |
| DTB magic | `d0 0d fe ed` (`0xD00DFEED`, valid FDT) |
| DTB totalsize field | `27,929` — matches appended length |
| DTB first 16 bytes | `d00dfeed 00006d19 00000038 00006a90` |

**Conclusion:** The file is exactly one gzip stream plus an appended DTB. There is no second gzip member and no overlap between trailer and DTB.

### 2.2 Resolution of the trailer/DTB overlap inconsistency

The prior report placed the gzip trailer at `0x624FC3`. That is the **first byte of the DTB**, not the trailer. Using consistent boundaries:

- The gzip trailer is `[0x624FBB, 0x624FC3)`.
- The DTB starts at `0x624FC3`.
- The trailer ends exactly where the DTB begins. No byte belongs to both.

The apparent overlap was a boundary-labeling error, not a file-structure anomaly.

### 2.3 Why `gzip -l` reported 7,300,718

`gzip -l` reads the ISIZE from the last four bytes of the file. Because an appended DTB follows the gzip stream, those last four bytes are not the gzip trailer. They are the last four bytes of the DTB string block:

```
last four bytes of file: 6e 66 6f 00  -> little-endian uint32 7,300,718
```

`7,300,718` is therefore a DTB string-block artifact (`"nfo\0"`), not a second gzip member and not a meaningful decompressed size. The authoritative ISIZE is the gzip trailer value `14,876,708`.

### 2.4 ARM64 Image header at offset 0x38

The decompressed output begins:

```
0x00: 08 00 00 14   code0        = 0x14000008  (b .+8)
0x04: 00 00 00 00   code1        = 0x00000000
0x08: 00 00 08 00 00 00 00 00   text_offset  = 0x00080000
0x10: 00 00 00 00 00 00 00 00   image_size   = 0x00000000
0x18: 00 00 00 00 00 00 00 00   flags        = 0
0x38: f7 03 00 aa               "magic" field = 0xAA0003F7 (not "ARM\x64")
```

- **ARM64 magic at 0x38:** **ABSENT.** The bytes are `f7 03 00 aa`, an AArch64 instruction (`mov x23, x0`), not `41 52 4d 64` (`"ARM\x64"`).
- **`text_offset`:** `0x80000`.
- **`image_size`:** `0`.
- **`code0`:** `0x14000008` (valid branch instruction).

**Interpretation:** This is a bootable legacy arm64 kernel Image header (MTK 3.10-era), consistent with `code0` and `text_offset`. It does **not** satisfy the modern arm64 Image magic requirement. The prior claim that the decompressed output is a fully modern “valid ARM64 Image” was overbroad; the correct statement is “legacy arm64 kernel Image with `code0=0x14000008` and `text_offset=0x80000`, no modern ARM64 magic.”

### 2.5 Checksum reconciliation

| Artifact | SHA-256 | Meaning |
|---|---|---|
| `boot-original.img-zImage` | `fd9d77ee313ba019b99ac92d640cf0d543fe71f26f7e17a56d88f97446c0540b` | Compressed gzip+DTB file |
| `boot-original.img-zImage.gunzip` | `b8854bf4a72407490336e7533444459011cbedf0144a8f7c84770d712143b821` | Decompressed kernel only (14,876,708 bytes) |
| `boot-original.img-zImage.fdt` | `4e47a0bcb5a000afc66cd78a3dade99fb7dc0747a0010b4bf8e6c23ef2b56519` | Appended DTB (27,929 bytes) |
| `boot-original.img-ramdisk.gz` | `f73c982552b0b8349c18400e0a8f60841b6b303fd5bd4edf053a2b486c1a1c75` | Compressed ramdisk |

`b8854bf4…` was independently reproduced twice: once by `gunzip -c` to stdout and once from the existing `.gunzip` artifact. `fd9d77ee…` is **not** the decompressed checksum.

### 2.6 What the zImage evidence does not prove

- It does not prove the kernel source commit used to build the stock image.
- It does not prove that every string in the image is reachable or functional.
- It does not prove the appended DTB is the runtime DTB; the bootloader may patch it (see §6.6).
- It does not prove the panel, touch, PMIC or audio drivers are correctly configured for the hardware; those require separate evidence.

---

## 3. Corrected Touchscreen Evidence

### 3.1 I²C identity, separated by layer

| Layer | Verified value | Evidence |
|---|---|---|
| Linux I²C adapter number | **2** | Device path `/sys/bus/i2c/devices/2-0020`; adapter `/sys/bus/i2c/devices/i2c-2` |
| Hardware I²C controller | **I2C2**, base `0x11009000` | `/sys/bus/i2c/devices/i2c-2/uevent`: `OF_FULLNAME=/bus/I2C2@0x11009000`; DTB `I2C2@0x11009000` reg `<0x11009000 0x1000>`, `cell-index=<2>` |
| Adapter name | `mt-i2c` (generic) | `/sys/class/i2c-adapter/i2c-2/name` = `mt-i2c` |
| I²C slave address | **`0x20`** (7-bit) | Device `2-0020`; `uevent` `MODALIAS=i2c:synaptics-tpd`; DTB board-info address not present (no touch child node) |
| EINT number | **6** | DTB `/bus/EINTC@0x1000B000/TOUCH_PANEL@6`: `interrupts=<0x06 0x02>` |
| Physical GPIO | **UNKNOWN** | EINT6 is an EINTC line number; no DTB GPIO property; `phys` is `synaptics_dsx_i2c/input0`, not a GPIO; `/sys/kernel/debug/gpio` lists only the controller header |
| Reset GPIO | **UNKNOWN** | No reset property in DTB; live `reset` attribute is write-only (`--w--w----`); no GPIO number exposed |

**Important:** Do not equate EINT 6 with GPIO 6. The DTB identifies an EINT line; the physical pin mapping is board code (codegen/GPIO header), which is not present in the available evidence.

### 3.2 EINT trigger type

- DTB property: `interrupts = <0x06 0x02>`.
- MT6795 EINT ABI (`include/linux/irqchip/mt-eic.h` in the available MT6795 tree):
  - `EINTF_TRIGGER_RISING = 0x00000001`
  - `EINTF_TRIGGER_FALLING = 0x00000002`
  - `EINTF_TRIGGER_HIGH = 0x00000004`
  - `EINTF_TRIGGER_LOW = 0x00000008`
- Therefore `0x02` decodes as **falling-edge trigger**.
- This is a software ABI decoding, not an inference from Allview board hardware. The stock BLU binding header is not available; the stock build’s exact trigger semantics are **STRONGLY INDICATED**, not independently confirmed.

There is no separate polarity cell. The trigger cell encodes the edge/level mode; “polarity” is not separately represented.

### 3.3 Phandle resolution for the touch interrupt

- `TOUCH_PANEL@6` is under `/bus/EINTC@0x1000B000`.
- `interrupt-parent = <0x0a>`.
- `EINTC@0x1000B000` has `phandle = <0x0a>` and `linux,phandle = <0x0a>`, `compatible = "mtk,mt-eic"`, `#interrupt-cells = <0x02>`, `reg = <0x1000B000 0x1000>`, `max_eint_num = <0xc0>`.
- The EINTC node itself is parented to the GIC (`interrupt-parent` at root is phandle `0x01`; GIC `compatible = "mtk,mt-gic"`, phandle `0x01`).
- The touch interrupt parent is therefore **EINTC**, not the GIC and not an I²C controller. The earlier statement that the parent was I²C2 was incorrect.

### 3.4 Runtime driver identity and binding

| Item | Value | Evidence |
|---|---|---|
| Driver name | `synaptics-tpd` | `/sys/bus/i2c/devices/2-0020/uevent`: `DRIVER=synaptics-tpd`; `MODALIAS=i2c:synaptics-tpd` |
| Driver symlink | `.../bus/i2c/drivers/synaptics-tpd` | `/sys/bus/i2c/devices/2-0020/driver` |
| Driver directory | Contains `2-0020`, `bind`, `uevent`, `unbind`; **no `module` symlink** | `/sys/bus/i2c/drivers/synaptics-tpd/` |
| Device binding | Bound | `2-0020/driver` symlink exists; `uevent` reports `DRIVER=synaptics-tpd` |
| DT/board-info origin | **Board-info**, not DT child node | `2-0020/uevent` has `DRIVER`/`MODALIAS` but **no `OF_NAME`/`OF_FULLNAME`**; I2C2 DTB node has **no child nodes** |
| Generic MediaTek framework | `mtk-tpd` | Kernel strings: `mtk-tpd: [mtk-tpd]Generic touch panel driver`, `mtk-tpd: Cap touch panel driver` |
| Specific Synaptics driver | `synaptics_dsx_i2c` | Input name `synaptics_dsx_i2c`; kernel strings `synaptics_dsx_i2c.c` |
| Driver source variant | `mediatek/gn_s3718/synaptics_dsx_i2c.c` | Kernel strings contain full build path `.../drivers/input/touchscreen/mediatek/gn_s3718/synaptics_dsx_i2c.c` (plus `fw_update`, `rmi_dev`, `test_reporting`) |
| Built-in vs module | **Built-in (strong)** | No `.ko` anywhere; no `/proc/modules`; no `module` symlink; source path embedded; `tpd_setting` is parameter-only |

### 3.5 Input-device attributes and multitouch limits

| Attribute | Value |
|---|---|
| `name` | `synaptics_dsx_i2c` |
| `phys` | `synaptics_dsx_i2c/input0` |
| `uniq` | empty |
| `properties` | `2` (`INPUT_PROP_DIRECT`) |
| `id/bustype` | `0x0018` |
| `id/vendor` | `0x0000` |
| `id/product` | `0x0003` |
| `id/version` | `0x2000` |
| `ABS_MT_SLOT` | min 0, max 9 (10 slots) |
| `ABS_MT_POSITION_X` | min 0, max 1439 |
| `ABS_MT_POSITION_Y` | min 0, max 2559 |
| `ABS_MT_TOUCH_MAJOR` | min 0, max 32 |
| `ABS_MT_TOUCH_MINOR` | min 0, max 32 |
| `ABS_MT_TRACKING_ID` | min 0, max 65535 |
| F54 family | `2` |
| F54 RX electrodes | `34` |
| F54 TX electrodes | `30` |
| F54 mapped RX | `33` |
| F54 mapped TX | `21` |
| F54 clock rate | `23200` |
| Build ID | `1967114` |
| Product info | `0x00 0x00` |
| `tpd_load_status` | `1` |
| `tpd_firmware_version` | `0,0` |
| `wake_gesture` | `1` |
| `full_pm_cycle` | `0` |

**Correction:** The prior report said “33 RX / 21 TX.” Those are the **mapped** electrode counts. The F54 raw counts are **34 RX / 30 TX**.

### 3.6 Runtime IRQ observation and power-state caveat

At the time of the final reads:

- `dumpsys power`: `mWakefulness=Asleep`, `Display Power: state=OFF`.
- Backlight: `0`.
- `/proc/interrupts` contains **no** `TOUCH_PANEL-eint` or EINT6 line. It contains:
  - `288: mt-eint ACCDET-eint`
  - `304: mt-eint iddig_eint`
  - `309: mt-eint mt6331-eint`
  - `310: mt-eint mt6332-eint`
- `/sys/kernel/debug/irq_domain_mapping` maps EINT hwirqs `0x00`, `0x10`, `0x15`, `0x16` (EINT 0, 16, 21, 22). EINT6 is not mapped.

This is an **unresolved runtime contradiction**: the DTB declares EINT6, and the touch driver is bound, but no EINT6 IRQ mapping is visible while the device is asleep. Possible explanations include suspend-time EINT teardown, a wake-gesture path not represented as a normal IRQ, or a driver IRQ request that is not active in this state. The evidence does **not** establish which is true. Active-state verification is required and was not performed because it would change device power state.

### 3.7 Touchscreen power/regulator evidence

- The DTB touch EINT node has **no** regulator, supply, voltage or reset property.
- Live PMIC sysfs exposes `LDO_VGP1`…`LDO_VGP4`, but there is **no evidence linking any of them to the touch controller**.
- At read time (device asleep):

| Rail | Status | Voltage (reported) |
|---|---|---|
| `LDO_VGP1` | `0` | `3000` |
| `LDO_VGP2` | `0` | `1200` |
| `LDO_VGP3` | `0` | `1200` |
| `LDO_VGP4` | `0` | `2800` |
| `LDO_VAUD32` | `1` | `3200` |
| `LDO_VIO28` | `1` | `2800` |

- `LDO_VGP1_STATUS=0` means the reported enable status is 0 at this moment. Because the device is asleep, this is consistent with suspend and does **not** prove the rail is unused by touch during operation.
- `LDO_VGP1_VOLTAGE=3000` is a reported/configured value, not an electrical measurement. It does **not** prove the touch rail is 3.0 V, and it does **not** prove the Allview 1.8 V assumption is wrong or right.

**Status:** Touchscreen regulator = **UNKNOWN**; touchscreen supply voltage = **UNKNOWN**; VGP1-to-touch connection = **UNKNOWN**.

### 3.8 What the touchscreen evidence does not prove

- It does not identify the exact Synaptics part number.
- It does not prove the physical GPIO for EINT6.
- It does not prove the reset GPIO.
- It does not prove the touch power rail or voltage.
- It does not prove the touch interrupt is functional in the active state.
- It does not prove that the Allview `synaptics/` driver is source-compatible with the stock `gn_s3718` driver.

---

## 4. Corrected Ramdisk and Module Inventory

### 4.1 Ramdisk facts

- Format: gzip-compressed cpio archive.
- File: `/home/user/android/purexl-original-boot/boot-original.img-ramdisk.gz`, 1,135,111 bytes, SHA-256 `f73c982552b0b8349c18400e0a8f60841b6b303fd5bd4edf053a2b486c1a1c75`.
- Extracted content: `init`, `init.rc`, `init.mt6795.rc`, `init.mt6595.rc`, `factory_init.rc`, `fstab.mt6795`, `ueventd.rc`, etc.
- **`.ko` files in ramdisk: 0.**

### 4.2 Module references and status

| Reference | Exact path in init | File exists? | Built-in / loadable | Init attempts load? | Registration independently established? |
|---|---|---|---|---|---|
| `m4u.ko` | `/system/lib/modules/m4u.ko` | **No** | **Built-in** (M4U IRQ 177/179 active; no `.ko`; no `/sys/module/m4u`) | **No** — line is commented `#insmod` in `init.mt6795.rc:237` and `init.mt6595.rc:223` | M4U active via `/proc/interrupts` (177, 179) |
| `mjc_kernel_driver.ko` | `/system/lib/modules/mjc_kernel_driver.ko` | **No** | **Built-in** (MJC IRQ 247 active; no `.ko`) | **No** — commented `#insmod` in `init.mt6795.rc:371` and `init.mt6595.rc:329` | MJC active via `/proc/interrupts` (247) |
| `mtk_drvb_73.ko` | `/system/lib/modules/mtk_drvb_73.ko` | **No** | Loadable (meta/factory only) | **Yes** — `meta_init.rc:219` | **Not established** |
| `sec.ko` | `/system/lib/modules/sec.ko` | **No** | Loadable (meta only) | **Yes** — `meta_init.rc:280` | **Not established** |
| `mtk_wmt_detect.ko` | `/system/lib/modules/mtk_wmt_detect.ko` | **No** | Loadable (factory/meta only) | **Yes** — `factory_init.project.rc:10`, `meta_init.project.rc:10` | **Not established** |
| `tpd_setting` | `/sys/module/tpd_setting/parameters/*` | n/a (sysfs) | **Built-in parameter holder** | **No `insmod`**; only `chown` in init | `tpd_load_status=1`; parameters readable |
| `tpd_debug` | `/sys/module/tpd_debug/parameters/*` | n/a (sysfs) | **Built-in parameter holder** | **No `insmod`**; only `chown` in init | Parameters readable |
| `tpd_misc` | `/sys/module/tpd_misc/parameters/*` | n/a (sysfs) | **Built-in parameter holder** | **No `insmod`** | Parameters readable |
| `mt6331.ko` | No init reference | **No** | **Built-in** (MT6331 strings + `mt6331-eint` IRQ) | **No** | `mt6331-eint` active (205 interrupts) |
| `ak4375.ko` | No init reference | **No** | **Built-in** (driver bound; no `module` link) | **No** | `4-0010` bound; DAI link present |
| Synaptics `mtk-tpd` | No `.ko` reference | **No** | **Built-in** (driver bound; source path embedded) | **No** | `2-0020` bound; `tpd_load_status=1` |

### 4.3 Module-directory evidence

- `/system/lib/modules`: **No such file or directory**.
- `/vendor/lib/modules`: **No such file or directory**.
- `/odm/lib/modules`: **No such file or directory**.
- `find /system /vendor /odm -maxdepth 5 -name "*.ko"`: **0 files**.
- `/proc/modules`: **No such file or directory**.
- `/sys/bus/i2c/drivers/synaptics-tpd/module`: **No such file or directory**.
- `/sys/bus/i2c/drivers/ak4375/module`: **No such file or directory**.
- `/sys/module/tpd_setting/`: only `parameters/`; no `initstate`, `coresize`, `sections` or `refcnt`.
- `/sys/module/tpd_debug/`: only `parameters/`.

**Conclusion:** The kernel has no loadable module inventory on this device. The touch, PMIC and AK4375 drivers are built in. An `insmod` line in an init script is not evidence of successful loading; in normal boot, the only referenced modules are either commented out or absent, and the files do not exist.

### 4.4 What the module evidence does not prove

- It does not prove `CONFIG_MODULES=n`; `/proc/config.gz` is absent, so the exact config is not available. The practical conclusion (no loadable modules present) is strong.
- It does not prove the meta/factory `insmod` lines ever succeeded; the `.ko` files are absent.
- It does not prove the touch driver’s IRQ path is functional; see §3.6.

---

## 5. PMIC and AK4375 Reconciliation

### 5.1 PMIC evidence layers

| Layer | Status | Evidence | What it does not prove |
|---|---|---|---|
| PMIC-related kernel strings | **CONFIRMED** | Decompressed kernel strings: `MT6331 PMIC CID=0x%x.`, `MT6332 PMIC CID=0x%x.`, `[CUST_EINT] mt6331_irq=%d`, `mt6332_upmu_*`, `VGP1`, `LDO_VGP1_STATUS`, `LDO_VGP1_VOLTAGE` | Strings do not prove the physical CID value |
| PMIC module references | **NOT FOUND** | No `insmod mt6331.ko`/`ak4375.ko`; `/system/lib/modules` absent; no `.ko` | `chown … /sys/devices/platform/mt-pmic/pmic_access` in init is a permission command, **not** proof that `mt6331.ko` exists |
| PMIC driver registration | **CONFIRMED** | `/proc/interrupts`: `mt6331-eint` (205), `mt6332-eint` (528); `irq_domain_mapping` hwirqs `0x15` (21) and `0x16` (22); `/sys/devices/platform/mt-pmic/` regulator tree; dmesg `mt6332_upmu_get_fg_nter` battery logs | Registration does not prove the exact physical package/CID |
| Physical PMIC identity | **UNKNOWN** | No CID value captured; no `pmic_id`/`chip_id` sysfs; boot log unavailable (`/proc/last_kmsg` corrupted; dmesg ring overwritten) | MT6331/MT6332-compatible operation is strongly indicated, but the physical model is not established |
| VGP1 availability | **CONFIRMED** | `/sys/devices/platform/mt-pmic/LDO_VGP1_STATUS`, `LDO_VGP1_VOLTAGE` exist | Availability does not prove touch use |
| VGP1 enable status | **CONFIRMED (value 0 at read time)** | `LDO_VGP1_STATUS=0` | Device was asleep; does not prove active-state status |
| VGP1 configured voltage | **CONFIRMED (value 3000 at read time)** | `LDO_VGP1_VOLTAGE=3000` | Reported/configured value, not an electrical measurement |
| Touchscreen regulator selection | **UNKNOWN** | No DTB property; no sysfs link; no driver evidence | VGP1 must not be assumed |

**PMIC conclusion:** MT6331/MT6332 software support is confirmed; both PMIC interrupt lines are runtime-active. The physical PMIC model remains **UNKNOWN** because no CID/package identity was read. The touchscreen rail remains **UNKNOWN**; VGP1 availability is not evidence of VGP1 use.

### 5.2 AK4375 evidence layers

| Layer | Status | Evidence | What it does not prove |
|---|---|---|---|
| Codec driver presence in stock kernel | **CONFIRMED** | Kernel strings: `AK4375 DAC`, `AK4375 PLL`, `AK4375 HP-Amp Analog Volume`, `[AK4375] %s fs=%d rclk=%d`, register names | Code presence does not prove binding by itself |
| Runtime I²C binding | **CONFIRMED** | `/sys/bus/i2c/devices/4-0010/driver -> .../drivers/ak4375`; `uevent`: `DRIVER=ak4375`, `OF_NAME=ak4375-codec`, `OF_FULLNAME=/bus/I2C4@0x11011000/ak4375-codec@0x10`, `OF_COMPATIBLE_0=dac,ak4375`, `MODALIAS=i2c:ak4375` | Binding does not prove audio routing or output |
| Built-in vs modular | **Built-in (strong)** | No `.ko`; no `module` symlink; no `/proc/modules` | Exact config not read |
| Machine-driver integration | **CONFIRMED (DAI-link level)** | `/proc/asound/cards`: `0 [mtsndcard] mt-snd-card`; `/proc/asound/pcm`: `00-00: MultiMedia1_PLayback ak4375-AIF1-0`; debugfs `asoc/codecs` includes `ak4375`; `asoc/dais` includes `ak4375-AIF1`; card dir `asoc/mt-snd-card/ak4375` | DAI-link registration does not prove routing, volume, or working playback/capture |
| Audio routing | **UNKNOWN** | DAPM routes not dumped; no playback test | Cannot infer from DAI link |
| Working playback/capture | **UNKNOWN** | Not tested; testing would change audio state | Binding ≠ working audio |

**AK4375 conclusion:** The codec driver is present, bound at I²C4 address `0x10`, and integrated into the `mt-snd-card` ASoC card as `ak4375-AIF1`. Machine-driver integration at the DAI-link level is confirmed. Audio routing and actual playback/capture remain **UNKNOWN**.

### 5.3 What the PMIC/AK4375 evidence does not prove

- It does not prove the physical PMIC CID/package.
- It does not prove VGP1 powers the touchscreen.
- It does not prove the touchscreen voltage.
- It does not prove AK4375 audio routing or output.
- It does not prove the Allview PMIC enum or AK4375 machine driver is source-compatible with BLU.

---

## 6. DTB Verification (Original DTB, Not Decompiled Assumptions)

Source: `/home/user/android/purexl-original-boot/boot-original.img-zImage.fdt` (27,929 bytes, SHA-256 `4e47a0bcb5a000afc66cd78a3dade99fb7dc0747a0010b4bf8e6c23ef2b56519`). Decompiled to `/tmp/blu-original-verified.dts` for inspection only; no DTB was modified.

### 6.1 Root, memory and CPU

| Property | Value |
|---|---|
| Root `model` | `MT6795` |
| Root `compatible` | `mediatek,MT6795` |
| Root `#address-cells` | `2` |
| Root `#size-cells` | `2` |
| Root `interrupt-parent` | phandle `0x01` (GIC) |
| `memory@00000000` `reg` | `<0x00 0x40000000 0x00 0x1e800000>` — start `0x40000000`, size `0x1e800000` (511,705,088 bytes = 488 MiB) |
| CPU nodes | `cpu@0` … `cpu@7` |
| CPU `enable-method` (all 8) | **`mt-boot`** |
| CPU `cpu-release-addr` | `<0x00 0x40000200>` |
| CPU `clock-frequency` | `0x77359400` (2,000,000,000 Hz) |

**Correction:** The prior claim of `enable-method = "hmt-boot"` is **CONTRADICTED** by the original DTB; the value is `mt-boot`.

### 6.2 I²C controllers and devices

| Node | Compatible | `cell-index` | `reg` | `interrupts` | `def_speed` | Children |
|---|---|---|---|---|---|---|
| `I2C2@0x11009000` | `mediatek,I2C2` | `2` | `<0x11009000 0x1000>` | `<0x00 0x56 0x08>` | `0x78` | **none** |
| `I2C4@0x11011000` | `mediatek,I2C4` | `4` | `<0x11011000 0x1000>` | `<0x00 0x58 0x08>` | `0x8c` | `ak4375-codec@0x10` |

- **I2C2 has no child nodes.** There is no Synaptics I²C child node in the DTB.
- **I2C4 has one child:** `ak4375-codec@0x10`.
- The runtime touch device is therefore created by board-info code, not by an I²C child node. This is corroborated by `2-0020/uevent` lacking `OF_NAME`/`OF_FULLNAME`.
- Do not confuse the controller base address (`0x11009000`) with the slave address (`0x20`). They are different layers.

### 6.3 Touch EINT node and phandle resolution

```
/bus/EINTC@0x1000B000/TOUCH_PANEL@6 {
    compatible = "mediatek, TOUCH_PANEL-eint";
    interrupt-parent = <0x0a>;
    interrupts = <0x06 0x02>;
    debounce = <0x06 0x00>;
};
```

- Parent: `/bus/EINTC@0x1000B000` (`compatible = "mtk,mt-eic"`, `phandle = <0x0a>`, `#interrupt-cells = <0x02>`, `reg = <0x1000B000 0x1000>`, `max_eint_num = <0xc0>`).
- EINTC’s own parent: GIC phandle `0x01` (`compatible = "mtk,mt-gic"`, phandle `0x01`).
- The touch node is an **EINT configuration node**, not an I²C device node.
- `interrupts = <0x06 0x02>` = EINT line 6, trigger flag `0x02` (falling edge per the MT6795 EINT ABI).
- `debounce = <0x06 0x00>` = EINT 6, debounce value 0.

### 6.4 AK4375 node

```
/bus/I2C4@0x11011000/ak4375-codec@0x10 {
    status = "ok";
    reg = <0x10>;
    compatible = "dac,ak4375";
    label = "ak4375";
};
```

- `status = "ok"`.
- `reg = <0x10>` (slave address `0x10` on I2C4).
- `compatible = "dac,ak4375"`.
- `label = "ak4375"`.
- **DTB warning:** `dtc` reports `reg` has invalid length (4 bytes) because the I2C4 node does not define `#address-cells`/`#size-cells` and the default is 2/1. The runtime driver still binds, so the practical address is `0x10`; the DTB is not cleanly specified.

### 6.5 No dedicated Synaptics I²C child node

- `fdtget -l /bus/I2C2@0x11009000` returns no children.
- `strings` on the DTB finds `TOUCH_PANEL@6` and `mediatek, TOUCH_PANEL-eint`, but no `synaptics`, `rmi`, `f54` or touch I²C node.
- Runtime `2-0020/uevent` has no `OF_*` properties; it is board-info instantiated.

**Conclusion:** The DTB contains an EINT configuration node for touch, not an I²C device node. The “touchscreen DT node” finding must be split into “EINT node CONFIRMED” and “I²C child node NOT FOUND.”

### 6.6 DTB inconsistencies and runtime differences

1. **Memory size mismatch:** Static DTB says `0x40000000 + 0x1e800000` (511,705,088 bytes = 488 MiB, ≈0.49 GB). Runtime `/proc/meminfo` says `2,775,776 kB` (≈2.65 GiB). The bootloader patches/augments runtime memory; the static DTB is not authoritative for installed RAM. The node name `memory@00000000` is also inconsistent with `reg` start `0x40000000`.
2. **Runtime cmdline differs from DTB `chosen/bootargs`:** DTB `bootargs` is `console=tty0 console=ttyMT0,921600n1 root=/dev/ram initrd=0x44000000,0x300000 loglevel=8`; runtime `/proc/cmdline` additionally contains `vmalloc=496M slub_max_order=0 slub_debug=O androidboot.hardware=mt6795 bootopt=64S3,32N2,64N2 lcm=1-gn_smd_s6e3ha0_wqhd fps=5904 vram=67108864 …`. This confirms bootloader cmdline augmentation.
3. **AK4375 `reg` length warning:** See §6.4. The binding succeeds despite the warning.
4. **I²C4 missing bus cells:** The `ak4375-codec@0x10` child inherits default address/size cells; this is a DTB hygiene issue, not a runtime binding failure.

### 6.7 What the DTB evidence does not prove

- It does not prove the physical GPIO for EINT6.
- It does not prove the reset GPIO.
- It does not prove the touch power rail or voltage.
- It does not prove the runtime memory size (bootloader patches it).
- It does not prove the stock kernel source or driver variant.
- It does not prove the touch EINT is active at runtime (see §3.6).

---

## 7. Corrected 17-Finding Evidence Register

The original register is restored to findings 1–17; the prior duplicate “10” numbering is removed. Statuses use only: **CONFIRMED**, **STRONGLY INDICATED**, **UNKNOWN**, **NOT FOUND IN SEARCHED LOCATIONS**, **NOT YET INVESTIGATED**, **CONTRADICTED**.

### Finding 1 — Touchscreen power supply regulator

- **Status:** **UNKNOWN**
- **Exact evidence:** DTB `/bus/EINTC@0x1000B000/TOUCH_PANEL@6` has no `regulator`, `supply`, `vdd` or `vcc` property. Live `/sys/devices/platform/mt-pmic/` exposes `LDO_VGP1`…`LDO_VGP4`, but no sysfs or DTB link to the touch device. The touch device has no regulator consumer link. `/sys/class/regulator/` is not present. At read time (device asleep), all four VGP status values are `0`.
- **What it does not prove:** It does not prove VGP1 or any other rail powers touch; it does not prove the rail is off during operation.
- **Next read-only step:** Static analysis of the stock `gn_s3718` driver’s `hwPowerOn` call and BLU board codegen; or an authorized active-state read with the display on. Do not use raw PMIC access.

### Finding 2 — Touchscreen supply voltage

- **Status:** **UNKNOWN**
- **Exact evidence:** No voltage property in the touch DTB node. Live reported values: `LDO_VGP1_VOLTAGE=3000`, `LDO_VGP2_VOLTAGE=1200`, `LDO_VGP3_VOLTAGE=1200`, `LDO_VGP4_VOLTAGE=2800`; all VGP status `0` while asleep. The Allview 1.8 V setting is Allview configuration, not BLU evidence.
- **What it does not prove:** It does not prove 1.8 V or 3.0 V for BLU touch; it does not distinguish configured from measured voltage.
- **Next read-only step:** Same as Finding 1; do not infer from Allview.

### Finding 3 — Exact Synaptics chip model

- **Status:** **UNKNOWN**
- **Exact evidence:** Input name `synaptics_dsx_i2c`; `id/bustype=0x0018`, `vendor=0x0000`, `product=0x0003`, `version=0x2000`; F54 `touch_controller_family=2`; raw electrodes `34 RX / 30 TX`; mapped `33 / 21`; `clock_rate=23200`; `buildid=1967114`; `productinfo=0x00 0x00`; stock source path `gn_s3718/synaptics_dsx_i2c.c`.
- **What it does not prove:** F54 family 2 and electrode counts do not identify the exact part number or firmware generation.
- **Next read-only step:** Read F54/F01 product-ID fields through the existing read-only sysfs/rmidev interfaces if exposed; inspect stock driver board data. No writes.

### Finding 4 — Touchscreen reset GPIO

- **Status:** **UNKNOWN**
- **Exact evidence:** No reset property in the DTB touch EINT node. Live `input3/reset` exists but is write-only (`--w--w----`); reading it is not possible without a write. `/sys/kernel/debug/gpio` prints only `GPIOs 0-212, mtk-gpio:` with no per-pin request table. No GPIO number is exposed.
- **What it does not prove:** It does not prove GPIO6, GPIO102 or any other reset pin.
- **Next read-only step:** Static analysis of the stock driver/board codegen; do not probe or toggle GPIO.

### Finding 5 — Touchscreen device-tree node

- **Status:** **CONFIRMED — EINT configuration node**; **NOT FOUND — I²C child node**
- **Exact evidence:** `/bus/EINTC@0x1000B000/TOUCH_PANEL@6`, `compatible="mediatek, TOUCH_PANEL-eint"`, `interrupt-parent=<0x0a>`, `interrupts=<0x06 0x02>`, `debounce=<0x06 0x00>`. Parent `EINTC@0x1000B000` has `phandle=<0x0a>`, `#interrupt-cells=<0x02>`. `I2C2@0x11009000` has **no children**. Runtime `2-0020/uevent` has no `OF_NAME`/`OF_FULLNAME`.
- **What it does not prove:** It does not prove an I²C DT child node, reset GPIO, or regulator.
- **Next read-only step:** None required for the EINT node; inspect board-info source if available for the touch I²C registration.

### Finding 6 — BLU PMIC model

- **Status:** **UNKNOWN (physical model)**; **CONFIRMED (MT6331/MT6332 software support and interrupt activity)**
- **Exact evidence:** Kernel strings `MT6331 PMIC CID=0x%x.`, `MT6332 PMIC CID=0x%x.`, `[CUST_EINT] mt6331_irq=%d`; `/proc/interrupts` `mt6331-eint` (205) and `mt6332-eint` (528); `/sys/kernel/debug/irq_domain_mapping` EINT hwirqs `0x15` (21) and `0x16` (22); dmesg `mt6332_upmu_get_fg_nter` battery reads; `/sys/devices/platform/mt-pmic/` regulator tree.
- **What it does not prove:** It does not prove the physical CID/package or that the pair is exactly MT6331+MT6332 rather than a compatible part.
- **Next read-only step:** Capture a boot log containing the `PMIC CID` line (requires reboot, not performed) or locate an exposed CID sysfs node (none found). Do not use raw PMIC reads.

### Finding 7 — BLU stock kernel strings/symbols

- **Status:** **CONFIRMED (presence)**
- **Exact evidence:** Decompressed kernel SHA-256 `b8854bf4…` (14,876,708 bytes). Strings include `MT6331`, `MT6332`, `AK4375`, `synaptics-tpd`, `mtk-tpd`, `gn_smd_s6e3ha0_wqhd`, and full source paths under `mediatek/gn_s3718/` for `synaptics_dsx_i2c.c`, `synaptics_dsx_fw_update.c`, `synaptics_dsx_rmi_dev.c`, `synaptics_dsx_test_reporting.c`.
- **What it does not prove:** A string or path does not prove every code path is reachable or configured; individual claims are separated in this register.
- **Next read-only step:** Symbol/disassembly analysis of the stock Image if deeper proof is required; no source modification.

### Finding 8 — BLU stock kernel logs

- **Status:** **NOT FOUND IN SEARCHED LOCATIONS**
- **Exact evidence:** `dmesg` has 1,413 lines of recent Android/battery logs, no boot-time PMIC/touch/panel lines. `/proc/last_kmsg` is 65,646 bytes but its payload is corrupted/zeroed after the header (`ram console header, hw_status: 0, fiq step 0…` followed by zeroes); no usable log lines. `/sys/fs/pstore` does not exist.
- **What it does not prove:** It does not provide boot-time driver behavior.
- **Next read-only step:** Capture a fresh boot log (requires reboot, not performed) or enable pstore (config/state change, not performed).

### Finding 9 — BLU device tree at runtime

- **Status:** **NOT FOUND IN SEARCHED LOCATIONS**
- **Exact evidence:** `/proc/device-tree`, `/sys/firmware/devicetree`, `/sys/firmware/devicetree/base`, `/sys/firmware/fdt` all absent.
- **What it does not prove:** It does not prove the static DTB equals the runtime DTB; the bootloader patches cmdline and likely memory.
- **Next read-only step:** Use static DTB plus `/proc/cmdline` and `/proc/meminfo`; enabling runtime DT exposure would be a config/state change and was not performed.

### Finding 10 — NVRAM/NVDATA backups

- **Status:** **NOT FOUND IN SEARCHED LOCATIONS**
- **Exact evidence:** By-name partitions exist: `nvram -> mmcblk0p2` (5,120 KiB), `protect1 -> mmcblk0p3` (10,240 KiB), `protect2 -> mmcblk0p4` (10,240 KiB), `secro -> mmcblk0p9` (6,144 KiB), `seccfg -> mmcblk0p5` (256 KiB). No `nvdata` named partition. No NVRAM/NVDATA/PROTECT/SECRO image found in `/home/user/android` at maxdepth 4.
- **What it does not prove:** It does not prove no backup exists on other media.
- **Next read-only step:** Inventory host/backup media; checksummed partition dumps are a later write operation and were not performed.

### Finding 11 — BLU recovery backup

- **Status:** **NOT FOUND IN SEARCHED LOCATIONS**
- **Exact evidence:** `recovery -> mmcblk0p8` (16,384 KiB = 16 MiB). No recovery image found in the searched paths.
- **What it does not prove:** It does not prove recovery is unavailable elsewhere.
- **Next read-only step:** Locate and checksum a recovery image if one exists; do not flash.

### Finding 12 — Multitouch coordinate limits

- **Status:** **CONFIRMED**
- **Exact evidence:** `getevent -pl` for `synaptics_dsx_i2c`: `ABS_MT_SLOT` max 9; `ABS_MT_POSITION_X` max 1439; `ABS_MT_POSITION_Y` max 2559; `ABS_MT_TOUCH_MAJOR`/`MINOR` max 32; `ABS_MT_TRACKING_ID` max 65535; `INPUT_PROP_DIRECT`. Framebuffer from debugfs: 1440×2560.
- **What it does not prove:** It does not prove calibration accuracy or that all ten slots are usable.
- **Next read-only step:** None required; an active touch test would be a later, separate validation.

### Finding 13 — Touchscreen wake/suspend

- **Status:** **STRONGLY INDICATED**
- **Exact evidence:** `wake_gesture=1`, `full_pm_cycle=0`; `input3/suspend` is write-only; device state `mWakefulness=Asleep`, display OFF, backlight `0`; no EINT6 line in `/proc/interrupts`; DTB touch node has no `wakeup` property. Kernel strings show `enable_wakeup`, `wake_switch`, `tpd_gesture`, `/dev/tpd_gesture`.
- **What it does not prove:** It does not prove the active-state wake IRQ or gesture behavior.
- **Next read-only step:** Authorized active-state/wake test; would change power state and was not performed.

### Finding 14 — Samsung S6E3HA0 panel driver

- **Status:** **CONFIRMED in stock kernel/runtime**; **NOT FOUND IN SEARCHED LOCATIONS in Allview source**
- **Exact evidence:** Kernel string `gn_smd_s6e3ha0_wqhd`; runtime `/proc/cmdline` contains `lcm=1-gn_smd_s6e3ha0_wqhd`; `/sys/kernel/debug/mtkfb` reports `LCM Driver=[gn_smd_s6e3ha0_wqhd] Resolution=1440x2560, Interface:DSI`, `State=Sleep`. `find`/`grep` for `s6e3ha0` or `gn_smd_s6e3ha0_wqhd` in the Allview tree returns nothing.
- **What it does not prove:** It does not prove the Allview source tree can build or supply this panel driver.
- **Next read-only step:** Obtain the BLU panel driver source or a compatible MT6795 implementation; do not port yet.

### Finding 15 — AK4375 machine driver

- **Status:** **CONFIRMED (codec driver + DAI link)**; **UNKNOWN (audio routing/function)**
- **Exact evidence:** I²C `4-0010` driver symlink to `ak4375`; `uevent` `DRIVER=ak4375`, `OF_NAME=ak4375-codec`, `OF_FULLNAME=/bus/I2C4@0x11011000/ak4375-codec@0x10`, `OF_COMPATIBLE_0=dac,ak4375`, `MODALIAS=i2c:ak4375`; `/proc/asound/cards` `0 [mtsndcard] mt-snd-card`; `/proc/asound/pcm` `00-00: MultiMedia1_PLayback ak4375-AIF1-0`; debugfs `asoc/codecs` includes `ak4375`; `asoc/dais` includes `ak4375-AIF1`; `asoc/mt-snd-card/ak4375` exists.
- **What it does not prove:** It does not prove DAPM routing, volume, speaker/headphone output, or capture.
- **Next read-only step:** Dump DAPM routes from debugfs (read-only); a later controlled playback test is outside this pass.

### Finding 16 — `cust_eint.h`

- **Status:** **CONFIRMED — generated, not a static source file**
- **Exact evidence:** Allview MT6795 build uses `codegen.dws` (DrvGen) to generate EINT/GPIO headers; there is no static `cust_eint.h` in the Allview source tree; generated headers are build artifacts.
- **What it does not prove:** It does not prove BLU EINT values; the BLU `codegen.dws`/generated header is not available.
- **Next read-only step:** Obtain the BLU codegen/generated header or recover the values from stock source; do not infer from Allview.

### Finding 17 — `cust_gpio_usage.h`

- **Status:** **CONFIRMED — generated; only variant copies exist**
- **Exact evidence:** The Allview tree contains variant static copies under controller-specific `inc/` directories (e.g., `synaptics_2202/inc/`) for different controllers; the active MT6795 header is generated at build time. No BLU-specific generated header is present.
- **What it does not prove:** It does not prove BLU GPIO numbering or reset mapping.
- **Next read-only step:** Obtain the BLU `codegen.dws`/generated GPIO header; do not infer from Allview.

---

## 8. Discrepancy Register

| # | Old claim | Correction | Evidence | Explanation |
|---|---|---|---|---|
| 1 | “Two concatenated gzip members” | **One gzip member + appended DTB** | Member `[0x000000, 0x624FC3)`; DTB `[0x624FC3, 0x62BCDC)`; one gzip magic at `0x0` | The decompressor’s `unused_data` is the appended DTB, not a second member |
| 2 | “Gzip trailer at 0x624FC3” | **Trailer `[0x624FBB, 0x624FC3)`; DTB starts `0x624FC3`** | Trailer bytes `19 7b 9a 23 24 00 e3 00` | `0x624FC3` is the DTB start, not the trailer start; boundaries were mislabeled |
| 3 | “Decompressed SHA-256 = fd9d77ee…” | **Decompressed SHA-256 = b8854bf4…; fd9d77ee… is the compressed file** | `sha256sum` of `.gunzip` and `gunzip -c` both yield `b8854bf4…` | Compressed and decompressed checksums were conflated |
| 4 | “Valid ARM64 Image magic at 0x38” | **Magic absent; bytes at 0x38 = `f7 03 00 aa`; `text_offset=0x80000`, `image_size=0`** | Header hex dump; `code0=0x14000008` | Legacy/pre-3.17 arm64 Image header, not a modern magic-bearing header |
| 5 | “gzip ISIZE = compressed input size” | **ISIZE = uncompressed size mod 2³² = 14,876,708; `gzip -l` reads the DTB tail** | Trailer ISIZE `0xE30024`; last 4 file bytes `6e 66 6f 00` = 7,300,718 | `gzip -l` is unreliable with an appended DTB |
| 6 | “Memory node starts at 0” | **Static DTB `reg` starts at `0x40000000`, size `0x1e800000`; runtime MemTotal ≈2.65 GiB** | DTB `reg=<0x00 0x40000000 0x00 0x1e800000>`; `/proc/meminfo` `2775776 kB` | Bootloader patches/augments memory; static DTB is not runtime RAM |
| 7 | “CPU enable-method = hmt-boot” | **`mt-boot`** | DTB `cpu@0..7` all `enable-method="mt-boot"` | Prior value was wrong |
| 8 | “EINT6 = GPIO6” | **EINT6 is an EINTC line; physical GPIO UNKNOWN** | DTB `TOUCH_PANEL@6` under EINTC; no GPIO property; `phys` is not GPIO | EINT number and GPIO number are different layers |
| 9 | “VGP1 is the touch supply / strongly indicated” | **UNKNOWN; no link** | No DTB regulator property; all VGP status `0` while asleep; no sysfs consumer link | Availability and Allview use are not BLU evidence |
| 10 | “Touch voltage 1.8 V or 3.0 V” | **UNKNOWN** | `LDO_VGP1_VOLTAGE=3000` only; configured/reported, unlinked, asleep | Reported value is not a measurement or a touch-rail proof |
| 11 | “MT6331 physically confirmed” | **Physical model UNKNOWN; MT6331/MT6332 software support CONFIRMED** | Strings + `mt6331-eint`/`mt6332-eint` runtime IRQs; no CID captured | Driver activity is not a CID/package read |
| 12 | “S6E3HA0 panel driver missing” | **CONFIRMED in stock runtime; NOT FOUND in Allview source** | `mtkfb` debugfs LCM driver; `/proc/cmdline lcm=…`; Allview find/grep empty | Missing from Allview ≠ missing from stock kernel |
| 13 | “AK4375 machine driver unknown” | **DAI link CONFIRMED; audio function UNKNOWN** | `/proc/asound/pcm ak4375-AIF1-0`; debugfs asoc codecs/dais | DAI registration ≠ working audio |
| 14 | “No `.ko` in ramdisk, but modules load from `/system/lib/modules`” | **No module directory, no `.ko`, no `/proc/modules`; relevant drivers built-in** | `ls` of module dirs fails; `find` 0 `.ko`; normal `insmod` lines commented; meta/factory `insmod` files absent | Module-loading premise was false |
| 15 | “Boot backup verified” | **Components verified; full boot image absent; other partitions not backed up** | Extracted zImage/fdt/ramdisk SHA-256; no `boot-original.img`; no recovery/nvram/protect/secro images | Component backup ≠ verified full-image rollback |
| 16 | “Candidate A is the same touch driver” | **Runtime name/address match only; stock source is `gn_s3718`, absent from Allview `synaptics/`** | Kernel source paths; Allview `find` empty; runtime `synaptics-tpd` | Driver name match is not source identity |
| 17 | “Touch interrupt parent is I2C2” | **Parent is EINTC phandle `0x0a`; EINTC parent is GIC phandle `0x01`** | DTB `interrupt-parent=<0x0a>`; EINTC `phandle=<0x0a>`; root `interrupt-parent=<0x01>` | Controller hierarchy was misread |
| 18 | “33 RX / 21 TX” | **Raw 34 RX / 30 TX; mapped 33 / 21** | F54 sysfs values | Raw vs mapped counts were conflated |

---

## 9. Unresolved Contradictions

These are **not** silently resolved. They remain open and require further evidence.

1. **Static DTB memory vs runtime RAM.** The static node says `0x40000000 + 0x1e800000` (511,705,088 bytes = 488 MiB, ≈0.49 GB); `/proc/meminfo` says ≈2.65 GiB. The bootloader’s fixup mechanism is inferred from cmdline differences, but the exact runtime memory node is not readable.
2. **EINT6 vs physical GPIO.** The DTB gives EINT6; no direct evidence maps it to a physical GPIO. The `phys` attribute is not GPIO evidence. Physical GPIO remains unknown.
3. **DTB EINT6 vs runtime IRQ absence.** The DTB declares EINT6, and the touch driver is bound, but no EINT6 IRQ mapping is visible in `/proc/interrupts` or `irq_domain_mapping` while the device is asleep. Active-state behavior is unknown.
4. **Touch driver source identity.** Runtime `synaptics-tpd` and address `0x20` match, but the stock source path is `gn_s3718/synaptics_dsx_i2c.c`, which is absent from the Allview `synaptics/` tree. Source equivalence is not established.
5. **Physical PMIC identity.** MT6331/MT6332 software support and interrupt activity are confirmed; the physical CID/package is not. `MT6331 PMIC CID=0x%x.` exists as a format string, but no CID value was captured.
6. **Touch power rail.** VGP1 is available, but no evidence links it to touch. All VGP rails were `0` while asleep. Active-state rail/voltage remains unknown.
7. **Boot backup completeness.** Extracted boot components are checksummed, but a complete `boot-original.img` is absent from the searched location. Rollback is not verified.
8. **AK4375 DAI link vs audio function.** The codec is bound and the DAI link exists, but routing, volume, speaker/headphone output and capture were not tested.
9. **Panel runtime driver vs source availability.** The stock kernel uses `gn_smd_s6e3ha0_wqhd`; the Allview source tree has no such driver. Port source availability is unresolved.
10. **DTB `ak4375-codec@0x10` `reg` warning vs successful binding.** `dtc` reports an invalid `reg` length due to missing bus cells, yet the runtime driver binds at `0x10`. The DTB hygiene issue is unresolved, though binding is confirmed.
11. **`memory@00000000` name vs `reg` address `0x40000000`.** The node name and the address do not match; this is a static-DTB naming inconsistency, not a runtime proof.
12. **Touch F54 values while asleep.** `tp_status=0`, `report_size=0`, `number_of_sensing_frequencies=0`, `tpd_firmware_version=0,0`, `productinfo=0x00 0x00`. These may be normal asleep/idle values or unpopulated fields; active-state values are unknown.

13. **Static DTB `reg` size arithmetic.** The size cell is `0x1e800000`, which is 511,705,088 bytes (488 MiB), not 490,733,568 bytes. Earlier text carried a miscomputed value; `fdtget -t x … /memory@00000000 reg` returns `0 40000000 0 1e800000`. The conclusion (static DTB is not runtime RAM) is unchanged.

---

## 10. Unresolved Hardware Blockers

Each blocker is stated with the exact missing evidence, the reason it cannot be closed by the permitted methods, and the minimal read-only step that could close it. None of these is closed by inference from the Allview tree.

### B1 — Physical PMIC identity

- **Missing:** CID/package value for the PMIC pair.
- **Why it is open:** No sysfs `pmic_id`/`chip_id`; `/proc/last_kmsg` payload is zeroed; the `dmesg` ring no longer contains boot-time PMIC lines. Reading the CID through the PMIC wrapper would require a raw register access, which is prohibited.
- **Read-only step that would close it:** A boot log captured at boot time containing `MT6331 PMIC CID=0x…` / `MT6332 PMIC CID=0x…` (requires a reboot, out of scope for this pass), or a vendor schematic/BOM.
- **Blocked work:** Any regulator-table authoring that depends on which PMIC variant supplies which rail.

### B2 — Touchscreen power rail and voltage

- **Missing:** The rail name and voltage actually feeding the Synaptics controller; whether it is a PMIC LDO, an external LDO, or a always-on rail.
- **Why it is open:** No `regulator`/`supply`/`vdd` property in the DTB touch EINT node; the touch device has no regulator consumer link; `LDO_VGP1..4` status was `0` and the device was asleep, so even an active VGP1 link would not be visible as a load. `LDO_VGP1_VOLTAGE=3000` is a configured value, not a measurement, and is not linked to touch.
- **Read-only step that would close it:** Static analysis of BLU board codegen / the stock `gn_s3718` `hwPowerOn` path in a BLU kernel source drop; or an authorized active-state read of rail status with the panel on.
- **Blocked work:** Any device-tree regulator phandle for touch; any assumption of 1.8 V vs 2.8 V vs 3.0 V.

### B3 — Touchscreen reset GPIO

- **Missing:** The physical GPIO number and polarity used for touch reset.
- **Why it is open:** No reset property in the DTB; the write-only `input3/reset` attribute exposes no number; `/sys/kernel/debug/gpio` emits only the controller header (`GPIOs 0-212, mtk-gpio:`) with no per-pin request table, so no exported/claimed line list is available. `/sys/class/gpio` does not exist and export is unavailable.
- **Read-only step that would close it:** BLU `codegen.dws` / generated `cust_gpio_usage*.h`; or the stock driver's board-data block recovered from the Image.
- **Blocked work:** Any reset sequence in a ported driver; any pinctrl entry for touch.

### B4 — Physical GPIO behind EINT6

- **Missing:** The pin-to-EINT mapping for line 6.
- **Why it is open:** EINT6 is confirmed as an EINTC line (`TOUCH_PANEL@6`, `interrupts=<0x06 0x02>`); the input `phys` string is not a GPIO; the EINTC node exposes no pin map in the readable tree.
- **Read-only step that would close it:** Interrupt/pinctrl routing table from BLU board codegen, or `irq_domain_mapping` while the touch IRQ is actually mapped (currently unmapped; see B5).
- **Blocked work:** Any pinctrl/EINT configuration copied from Allview.

### B5 — Touch interrupt registration and event delivery

- **Missing:** Positive proof that the touch IRQ is requested and delivered in the active state.
- **Why it is open:** `tpd_load_status=1` proves driver load only. While asleep, `/proc/interrupts` has no `TOUCH_PANEL-eint` line and `irq_domain_mapping` shows only EINT hwirqs `0x00`, `0x10`, `0x15`, `0x16`. The evidence cannot distinguish suspend teardown, a wake-gesture-only path, or a driver IRQ that is never requested.
- **Read-only step that would close it:** An authorized wake/touch interaction followed by a read of `/proc/interrupts` and the touch counters. This changes device power state, so it was not performed.
- **Blocked work:** Any claim that touch works, and any IRQ-related porting decision.

### B6 — Display panel driver source

- **Missing:** The `gn_smd_s6e3ha0_wqhd` driver source and its DSI/backlight/ESD integration.
- **Why it is open:** The driver is present and active in the stock kernel (`mtkfb` reports it; cmdline selects it), but neither `s6e3ha0` nor `gn_smd_s6e3ha0_wqhd` exists anywhere in the Allview tree.
- **Read-only step that would close it:** A BLU-published or leaked MT6795 kernel source, or an independently maintained MT6795 S6E3HA0 panel driver.
- **Blocked work:** Any display bring-up on LineageOS 14.1; the device would boot to a dead panel without it.

### B7 — Touch driver source identity

- **Missing:** The stock `mediatek/gn_s3718/synaptics_dsx_i2c.c` variant and its board data.
- **Why it is open:** Runtime `synaptics-tpd` at `0x20` matches functional behaviour, but the Allview tree ships a different `synaptics/` integration and contains no `gn_s3718` directory. Name/address equivalence is not source equivalence.
- **Read-only step that would close it:** Recover the BLU source path or diff the stock driver behaviour (F54/F01 sysfs surface) against the Allview variant attribute by attribute.
- **Blocked work:** Reusing the Allview Synaptics driver unchanged.

### B8 — AK4375 audio routing and function

- **Missing:** Verified DAPM route, speaker/headphone/receiver mapping, and any playback or capture proof.
- **Why it is open:** Binding and the `ak4375-AIF1` DAI link are confirmed; DAPM routes were not dumped and no audio was played (playing audio would change device state and is a functional test, not a read-only inspection).
- **Read-only step that would close it:** Read-only dump of `/sys/kernel/debug/asoc/mt-snd-card/dapm/*` route tables.
- **Blocked work:** Any claim of working audio; any mixer/route configuration in a port.

### B9 — Rollback assets

- **Missing:** A full `boot` image and any image for `recovery`, `nvram`, `protect1`, `protect2`, `secro`.
- **Why it is open:** Only the extracted boot components (zImage, DTB, ramdisk) are present and checksummed. Dumping partitions is a read of the device but writing the images to host storage is a separate operation that was not performed in this pass, and no prior dumps were found.
- **Read-only step that would close it:** Locate an existing dump set on other media, or (as a separate, explicitly authorized step) dump and checksum the partitions before any write ever occurs.
- **Blocked work:** Any flashing, any test boot, because there is no verified path back.

### B10 — Runtime device tree and boot log

- **Missing:** The runtime (bootloader-patched) DTB and a boot-time kernel log.
- **Why it is open:** `/proc/device-tree`, `/sys/firmware/fdt`, `/sys/fs/pstore` are all absent; `/proc/last_kmsg` is header-only with a zeroed payload.
- **Read-only step that would close it:** A reboot with log capture (state change, not permitted here).
- **Blocked work:** Confirming the runtime memory map and any boot-time driver probe order or failure.

### Blocker interaction summary

| Blocker | Blocks DT authoring | Blocks driver port | Blocks build | Blocks boot test |
|---|---|---|---|---|
| B1 PMIC identity | Yes (regulators) | Partly | No | No |
| B2 Touch rail/voltage | Yes | Yes | No | No |
| B3 Touch reset GPIO | Yes | Yes | No | No |
| B4 EINT6 pin map | Yes | Yes | No | No |
| B5 Touch IRQ delivery | No | Yes | No | Yes (verification) |
| B6 Panel driver source | Yes | Yes | Yes | Yes |
| B7 Touch driver source | No | Yes | Partly | No |
| B8 Audio routing | Yes (audio nodes) | Partly | No | No |
| B9 Rollback assets | No | No | No | **Yes** |
| B10 Runtime DT / boot log | Yes | Partly | No | No |

---

## 11. Revised Go / No-Go Assessment

The prior Go/No-Go was based on claims that this pass contradicts. The revised assessment is stricter.

### Gate definitions

- **G1 — Identity established:** SoC, PMIC, touch controller, panel and codec identified with evidence that distinguishes software support from physical part identity.
- **G2 — Pin/rail mapping established:** Touch reset GPIO, EINT6 pin, touch supply rail and voltage each confirmed by direct evidence, not by Allview inheritance.
- **G3 — Functional baseline established:** Touch IRQ delivery and audio routing demonstrated, or explicitly scoped out of the first milestone.
- **G4 — Rollback verified:** A complete, checksummed, restorable set of the partitions that will ever be written.
- **G5 — Source availability:** Every driver the device needs at boot exists in the chosen source tree.

### Gate status

| Gate | Status | Reason |
|---|---|---|
| G1 | **PARTIAL — NO-GO** | SoC (`MT6795`, `Hardware: MT6795`) and panel (`gn_smd_s6e3ha0_wqhd`) and codec (`ak4375` @ `0x10`) are confirmed. Physical PMIC identity is **UNKNOWN**. Exact Synaptics part is **UNKNOWN**. |
| G2 | **NO-GO** | Touch rail, touch voltage, reset GPIO, and EINT6 physical pin are all **UNKNOWN**. |
| G3 | **NO-GO** | Touch IRQ delivery is unresolved; audio routing is unverified. |
| G4 | **NO-GO** | Only boot components are preserved. No verified recovery/NVRAM/PROTECT/SECRO images. |
| G5 | **NO-GO** | `gn_smd_s6e3ha0_wqhd` and `mediatek/gn_s3718/` are absent from the Allview tree. |

### Activity decisions

| Activity | Decision | Justification |
|---|---|---|
| Source modification (kernel, DT, defconfig, vendor files) | **NO-GO** | G1 and G2 are not met. Editing DT regulator/GPIO/EINT values would require guessing the exact quantities this pass proved unknown. |
| Compile-only build | **NO-GO** | Compiling the Allview tree would not exercise the BLU panel or touch driver (both absent), so a successful build would carry no signal about this device and would create a false impression of progress. |
| Test boot of any built image | **NO-GO** | G4 is not met: there is no verified rollback. A boot attempt without a restorable backup risks an unrecoverable device. |
| Flashing or writing any partition | **NO-GO** | Same as above; prohibited by scope as well. |
| Continued read-only investigation | **GO** | This is the only activity that is both permitted and productive. |
| Independent re-verification of this report's checksums | **GO** | Reproducible from the preserved artifacts; see §12. |

### What would move the assessment

The minimum evidence set that would lift the first two gates, in the order that costs least:

1. A BLU MT6795 kernel source drop or `codegen.dws` (closes B2, B3, B4, B6, B7 in one step).
2. A boot log captured at boot (closes B1, B10).
3. An authorized active-state observation of rails and `/proc/interrupts` (closes B2 partially, B5).
4. A read-only DAPM dump (closes B8 partially).
5. An authorized, checksummed partition dump set written to host storage (closes B9 / G4).

Note: items 3 and 5 involve device-state or storage-write operations outside this pass and would need explicit authorization. Items 1 and 2 are the highest-value and require no device modification beyond a reboot for item 2.

### Explicit non-decisions

- This pass does **not** conclude that the device cannot be ported. It concludes that the evidence needed to start is missing.
- This pass does **not** select any regulator, GPIO, EINT pin, voltage, or driver variant.
- This pass does **not** endorse "try it and see"; without G4 that is not a recoverable experiment.

---

## 12. Reproducibility and Provenance

All conclusions above rest on artifacts that can be re-checked without touching the device.

### 12.1 Host artifacts (WSL)

| Artifact | Size | SHA-256 | Re-check command |
|---|---|---|---|
| `boot-original.img-zImage` | 6,470,876 | `fd9d77ee…c0540b` | `sha256sum` |
| `boot-original.img-zImage.gunzip` | 14,876,708 | `b8854bf4…143b821` | `sha256sum`; `gunzip -c` reproduces it |
| `boot-original.img-zImage.fdt` | 27,929 | `4e47a0bc…b56519` | `sha256sum`; `fdtget` / `dtc` |
| `boot-original.img-ramdisk.gz` | 1,135,111 | `f73c9825…c1a1c75` | `sha256sum` |

Direct checks used in this pass:

```
gunzip -c boot-original.img-zImage > /tmp/k.img   # one member; trailing bytes are the DTB
python3 - <<'EOF'                                 # member end and trailer
...decompressobj.eof / unused_data...
EOF
fdtget -t x boot-original.img-zImage.fdt /memory@00000000 reg
# -> 0 40000000 0 1e800000
```

### 12.2 Live-device reads (read-only)

Every device command used was a read: `cat`, `ls`, `grep`, `getevent -pl`, `dumpsys power`, `dmesg`, `mount`, `find`. No `devmem`, `i2cset`, `i2cdetect`, PMIC write, GPIO export, module load/unload, service restart, or partition write was issued.

Known limits of the live evidence:

- The final reads occurred with `mWakefulness=Asleep`, display OFF, backlight `0`. Regulator status, touch status and interrupt counters are asleep-state values.
- `/proc/last_kmsg` was captured but contains a valid header followed by zeros; it yielded no log lines.
- `dmesg` contained only recent runtime lines (1,413), not boot-time probe lines.

### 12.3 What this pass deliberately did not do

- No kernel or Android build.
- No source, DT, defconfig, vendor, or init modification.
- No flash, erase, format, or partition write.
- No PMIC register, GPIO state, regulator, or I²C bus change.
- No inference of BLU hardware from Allview configuration.

---

## 13. Status Ledger (one line per claim class)

| Claim | Status |
|---|---|
| zImage is one gzip member + appended DTB | **CONFIRMED** |
| Gzip trailer at `[0x624FBB, 0x624FC3)`, CRC/ISIZE match | **CONFIRMED** |
| Decompressed kernel SHA-256 `b8854bf4…` | **CONFIRMED** |
| Legacy arm64 header (no `ARM\x64` at 0x38) | **CONFIRMED** |
| Static DTB memory `0x40000000 + 0x1e800000` (488 MiB) | **CONFIRMED** as static content; not runtime RAM |
| CPU `enable-method = "mt-boot"` | **CONFIRMED** |
| Touch is on I²C2 (`0x11009000`) at `0x20` | **CONFIRMED** |
| Touch EINT line 6, falling edge | **CONFIRMED** (line) / **STRONGLY INDICATED** (edge semantics from MT6795 ABI) |
| Touch physical GPIO | **UNKNOWN** |
| Touch reset GPIO | **UNKNOWN** |
| Touch power rail / voltage | **UNKNOWN** |
| Touch IRQ delivery in active state | **UNKNOWN** |
| Touch driver bound, built-in | **CONFIRMED** |
| Stock touch driver is `gn_s3718` variant | **STRONGLY INDICATED** (embedded source paths) |
| Exact Synaptics part number | **UNKNOWN** |
| MT6331/MT6332 software support and EINT activity | **CONFIRMED** |
| Physical PMIC CID/package | **UNKNOWN** |
| VGP1 exists, reports 3000, status 0 while asleep | **CONFIRMED** as sysfs values |
| VGP1 supplies touch | **UNKNOWN** |
| Panel `gn_smd_s6e3ha0_wqhd`, 1440×2560, DSI | **CONFIRMED** in stock runtime |
| Panel driver in Allview source | **NOT FOUND IN SEARCHED LOCATIONS** |
| AK4375 bound at I²C4 `0x10`, DAI link `ak4375-AIF1` | **CONFIRMED** |
| AK4375 audio output/routing | **UNKNOWN** |
| No loadable modules on device | **CONFIRMED** |
| Runtime DTB exposed | **NOT FOUND IN SEARCHED LOCATIONS** |
| Boot-time kernel log | **NOT FOUND IN SEARCHED LOCATIONS** |
| Full boot/recovery/NVRAM/PROTECT/SECRO backups | **NOT FOUND IN SEARCHED LOCATIONS** |
| Prior "two gzip members" claim | **CONTRADICTED** |
| Prior "memory starts at 0" claim | **CONTRADICTED** |
| Prior "hmt-boot" claim | **CONTRADICTED** |
| Prior "EINT6 = GPIO6" claim | **CONTRADICTED** |
| Prior "modules load from `/system/lib/modules`" claim | **CONTRADICTED** |
| Prior "boot backup verified (full image)" claim | **CONTRADICTED** |

---

## 14. Overall Verdict

The stock BLU Pure XL boot image is now described at byte-exact resolution, and the device's live driver binding for touch, PMIC and codec is established at the level the permitted interfaces allow. Eighteen prior claims were wrong, incompletely stated, or unsupported, and each is corrected in §8 with its replacement evidence; thirteen contradictions remain open in §9.

The unknowns that remain are not gaps in effort; they are gaps that the permitted read-only interfaces cannot close:

- physical PMIC identity,
- touch power rail and voltage,
- touch reset GPIO,
- the physical pin behind EINT6,
- active-state touch interrupt delivery,
- audio routing,
- and a verified rollback set.

Because those unknowns sit directly on the decisions a kernel port would make, the only defensible position is to stop before authoring any change. **The baseline is accepted as a description of what is known; it is not accepted as a green light to port.**
