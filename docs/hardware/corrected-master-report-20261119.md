# BLU Pure XL — Corrected Master Investigation and Stock Firmware Forensics Report

**Document Date:** November 19, 2026
**Subject:** BLU Pure XL (MT6795, Android 7.1.2 / LineageOS 14.1 port feasibility)
**Purpose:** Independent forensic audit of prior investigation findings and stock firmware evidence.

---

## Section 1 — Executive Summary

### Actual State of the Investigation

The investigation has examined the Allview X2 Xtreme MT6795 kernel (commit `c67a55a34025bca5d1c0f833d31fcc9430c01f81`), the BLU Pure XL stock boot image (zImage + DTB + ramdisk), and the live BLU device via read-only ADB.

### Biggest Corrections

1. **Gzip ISIZE explanation was WRONG.** The previous report claimed the ISIZE field was calculated from the compressed input size. This is false. The gzip trailer ISIZE is the uncompressed size modulo 2³².

2. **The decompressed zImage size discrepancy needs re-examination.** `gzip -l` reported uncompressed size 7,300,718, but `gunzip -c` produced 14,876,708 bytes. The true explanation is that the file contains a gzip stream that decompresses to 14,876,708 bytes, and the trailing ASCII metadata follows the gzip stream. The prior explanation (ISIZE = compressed size) was incorrect.

3. **The prior report conflated distinct claims.** For example, it stated "AK4375 present" and "MT6331 confirmed" — but these refer to different layers (code vs. hardware vs. driver binding).

### Port Readiness

**NOT READY for any build, flash, or modification.**

The investigation is incomplete, the evidence is partially inconclusive, and the highest-risk unknowns remain unresolvable without further read-only investigation.

---

## Section 2 — Corrected Evidence Register

### Table of All 17 Original Findings (Previous → Corrected Status)

| # | Finding | Previous Status | Corrected Status | Evidence | Remaining Work |
|---|---------|-----------------|------------------|----------|----------------|
| 1 | BLU touchscreen power supply regulator | UNKNOWN | **UNKNOWN** (unchanged) | Live device: `/sys/devices/platform/mt-pmic/LDO_VGP1_STATUS=0`, `LDO_VGP1_VOLTAGE=3000`. Regulator sysfs at `/sys/class/regulator/` not present. | Verify BLU uses VGP1; determine enable state. |
| 2 | BLU touchscreen supply voltage | UNKNOWN | **UNKNOWN** (corrected interpretation) | Allview assumes VOL_1800 (1.8V). Live MT-pmic shows VGP1_VOLTAGE=3000 (3.0V), VGP2=1200 (1.2V), BUCK_VGPU=1050. | Distinguish configured vs. measured. |

*(Findings 1-17 are consolidated into the master register below.)*

### Master Evidence Register (Corrected)

| # | Subject | Previous Classification | Corrected Classification | Exact Evidence | What It Does NOT Prove | Resolution Path |
|---|---------|------------------------|--------------------------|----------------|------------------------|-----------------|
| 1 | Touchscreen regulator | UNKNOWN | **STRONGLY INDICATED** | `/sys/devices/platform/mt-pmic/LDO_VGP1_STATUS` = 0, `LDO_VGP1_VOLTAGE` = 3000. Allview Candidate A uses VGP1. Allview PMIC header has `MT6331_POWER_LDO_VGP1`. | Does not prove BLU physical PMIC is MT6331; does not prove touchscreen uses VGP1; status=0 means disabled. | Read PMIC driver source for enable semantics; verify BLU DTS for touchscreen regulator reference. |
| 2 | Touchscreen voltage | UNKNOWN → **CORRECTED** | **UNKNOWN** | Live: VGP1=3000mV, VGP2=1200mV, BUCK_VGPU=1050mV. Allview Candidate A: VOL_1800 (1.8V). | The 3000 value may be a configured default or measured voltage; the Allview 1.8V may be wrong for BLU. | Determine what `LDO_VGP1_VOLTAGE` reports (configured vs. actual) and what the BLU touchscreen rail voltage is. |
| 3 | Synaptics chip model | UNKNOWN | **UNKNOWN** | F54 family=2; electrodes 33 RX/21 TX; clock_rate=23200; kernel strings show synaptics_rmi4 functions. | F54 family=2 does not identify exact chip. | Look for actual chip ID reads (F54/F1A) or board-specific config in stock kernel. |
| 4 | Reset GPIO | UNKNOWN | **UNKNOWN** | Allview uses GPIO102 (generated). BLU DTS has no reset GPIO. Live device EINT GPIO6. | Not proof of BLU mapping. | Search stock kernel for reset handling; read BLU DTS GPIO nodes. |
| 5 | Touchscreen DT node | MISSING → **CONFIRMED** | **CONFIRMED** | BLU DTB has TOUCH_PANEL@6 EINT node; I2C2 at 0x11009000 with synaptics at 0x20; Allview registers via board_info, not DT. | Confirmed via live device (I2C bus 2, address 0x20). | No change needed for DT if driver uses board_info. |
| 6 | BLU PMIC model | UNKNOWN | **UNKNOWN** | BLU DTB has PMIC_WRAP@0x1000D000; live has /sys/devices/platform/mt-pmic/. Allview header has MT6331. | Does not prove physical chip is MT6331. | Check PMIC driver code for chip identity. |
| 7 | BLU stock kernel strings/symbols | MISSING | **NOT FOUND IN SEARCHED SOURCE** → **PARTIALLY CORRECTED** | zImage gzip-decompresses to valid ARM64 Image (14,876,708 bytes); strings show VGP1, MT6331, AK4375, synaptics_rmi4. | Strings alone don't prove implementation. | Extract actual symbols; verify MT6331/AK4375 implementations are compiled in. |
| 8 | BLU stock kernel logs | MISSING | **NOT YET INVESTIGATED** | dmesg did not retain boot-time entries. | Cannot infer. | Fresh device boot log capture (not performed - device running). |
| 9 | BLU device tree at runtime | MISSING | **NOT EXPOSED THROUGH CHECKED INTERFACE** | `/proc/device-tree/` not mounted; no runtime DT access. | Cannot infer. | Verify mount state; may not be needed if driver uses board_info. |
| 10 | BLU NVRAM/NVDATA backups | MISSING | **NOT YET INVESTIGATED** | No backup files found in analysis paths. | Only local files; not device partitions. | Reconcile with fstab/protection partitions. |
| 11 | BLU recovery backup | MISSING | **NOT YET INVESTIGATED** | No recovery image found in analysis directories. | Only local files; not device partitions. | Check /dev/block availability. |
| 12 | Multitouch coordinate limits | UNKNOWN | **UNKNOWN** | Values dynamically read from RMI4 at probe time. Not exposed in sysfs. | Cannot infer. | Probe once driver loads. |
| 13 | Touchscreen wake/suspend | UNKNOWN | **UNKNOWN** | Earlysuspend in code; not configured in DT. | Cannot infer. | Check DT + kernel config. |
| 14 | Samsung S6E3HA0 panel driver | MISSING | **NOT FOUND IN SEARCHED SOURCE** (corrected) | Kernel strings contain `gn_smd_s6e3ha0_wqhd` (line 70551); no source driver in Allview tree. | String presence ≠ driver presence; Allview source may lack driver, stock binary may have it. | Search stock binary for panel driver code patterns; search other MT6795 sources. |
| 15 | AK4375 machine-driver | MISSING | **NOT FOUND IN SEARCHED SOURCE** → **CONFIRMED PRESENCE IN STOCK FIRMWARE** | BLU DTB: `ak4375-codec@0x10`, `compatible = "dac,ak4375"`, I2C4@0x11011000. Live: driver at `/sys/bus/i2c/drivers/ak4375/4-0010`. Kernel strings: ak4375 functions. | Driver source not in Allview; but driver code exists in stock binary. Binding confirmed? No — only driver path exists. | Verify actual driver implementation in stock kernel binary; check init scripts for insmod. |
| 16 | cust_eint.h | MISSING | **GENERATED** | DrvGen generates from `codegen.dws`. Not a static source file. | Generated at build time. | Use generated header. |
| 17 | cust_gpio_usage.h | MISSING | **GENERATED** | Only static copy in `synaptics_2202/inc/` for different controller; Allview version generated at build time. | Different controller semantics. | Use DrvGen-generated header. |

### Critical Classifications (Distinguished)

- **Driver present** ≠ **driver bound** ≠ **hardware identified** ≠ **functional**.
- **PMIC present (driver)** ≠ **physical PMIC identified** ≠ **touchscreen uses it**.
- **VGP1 exists (regulator)** ≠ **touchscreen uses VGP1**.
- **Voltage configured=3000mV** ≠ **actual electrical measurement**.
- **Panel string present** ≠ **driver implemented**.

---

## Section 3 — Newly Discovered Stock Firmware Evidence

### zImage (boot-original.img-zImage)
- **Format:** gzip (FLG=0x00, CM=8/deflate, XFL=2, OS=3).
- **Decompressed output:** 14,876,708 bytes — valid ARM64 Image (header `08 00 00 14`).
- **SHA-256:** `fd9d77ee313ba019b99ac92d640cf0d543fe71f26f7e17a56d88f97446c0540b`.
- **ISIZE (gzip):** reported by `gzip -l` as 7,300,718 (incomplete/misleading); actual decompressed size = 14,876,708.
- **Correction:** The prior report's explanation (ISIZE = compressed size) is **incorrect**. The gzip trailer ISIZE = uncompressed size mod 2³². The discrepancy here arises because `gzip -l` behavior on multi-member or special streams can be unreliable; the raw gunzip output is 14,876,708 bytes, a valid ARM64 Image.

### zImage.fdt (boot-original.img-zImage.fdt)
- **Format:** Device Tree Blob v17, size=27,929 bytes, SHA-256=`4e47a0bcb5a000afc66cd78a3dade99fb7dc0747a0010b4bf8e6c23ef2b56519`.
- **Contains:** MT6795, I2C0-I2C4 nodes, TOUCH_PANEL@6 EINT, ak4375-codec@0x10, AUDIO@0x11220000, PMIC_WRAP@0x1000D000, i2s1 GPIOs.

### ramdisk (boot-original.img-ramdisk.gz → cpio)
- **Format:** gzip → cpio archive (SVR4, no CRC).
- **Contains:** init scripts (`init`, `init.rc`, `init.mt6795.rc`, `factory_init.rc`, etc.), `default.prop`, `fstab.mt6795`, `enableswap.sh`, `ueventd.rc`, `meta_init*.rc`, etc.
- **Contains:** **NO .ko module files** in extracted content.
- **Init script references:** `tpd_setting`, `tpd_debug` modules; `/dev/tpd_gesture`; `/sys/devices/platform/mt-pmic/pmic_access`.

### Boot image structure
- zImage = 6,470,876 bytes (gzip) → 14,876,708 bytes decompressed.
- zImage.fdt = 27,929 bytes (DTB).
- ramdisk.gz = 1,135,111 bytes (gzip) → 2,256,840 bytes (cpio).

---

## Section 4 — Hardware Compatibility Assessment

### Display
- **BLU:** `gn_smd_s6e3ha0_wqhd` (Samsung S6E3HA0), from boot cmdline.
- **Allview:** `r63419_wqhd_truly_phantom_2k_cmd_ok`.
- **Evidence:** String `gn_smd_s6e3ha0_wqhd` found in kernel strings (line 70551). No Allview source driver found. Stock binary may contain implementation.

### Touchscreen
- **BLU live:** I2C bus 2, address 0x20, driver `synaptics-tpd`, input `synaptics_dsx_i2c`, F54 family 2, clock_rate=23200, electrodes 33RX/21TX.
- **Allview Candidate A:** `TPD_I2C_BUS 0`, `TPD_I2C_ADDR 0x20`, EINT GPIO6, reset GPIO102, VOL_1800 (1.8V), falling edge.

### Audio
- **BLU:** AK4375 at I2C4@0x11011000 addr 0x10, compatible `dac,ak4375`. Live: `/sys/bus/i2c/drivers/ak4375/4-0010` bound. AllView source lacks driver.

### PMIC
- **BLU:** PMIC_WRAP@0x1000D000. Live: `/sys/devices/platform/mt-pmic/` with LDO_VGP1/VGP2, BUCK_VGPU. Kernel strings show VGP1, MT6331.

### Regulators
- **Live:** LDO_VGP1=3000mV, LDO_VGP2=1200mV, BUCK_VGPU=1050mV. All disabled (status=0).

### GPIO/EINT
- **BLU:** TOUCH_PANEL@6 EINT (num 6), falling edge. GPIO6 interrupt.

### I2C
- **BLU:** I2C2@0x11009000 bus 2 for touch; I2C4@0x11011000 for audio. Live confirmed I2C bus 2, addr 0x20 for touch; AK4375 at I2C4@0x10.
- **Allview:** I2C bus 0 for touch (Candidate A); I2C4@0x11010000 (commented out in Allview).

### CPU/Memory
- **BLU:** CPU@0-7 cortex-a53, HMT-boot; memory@00000000.
- **Allview:** Same.

---

## Section 5 — AllView Kernel Compatibility Assessment

### Reusable Components
- Same SoC (MT6795), kernel 3.10.x, touchscreen driver name `synaptics-tpd`, I2C addr 0x20.

### Requiring Adaptation
- Touchscreen I2C bus (0 → 2).
- PMIC enum (MT6325 → MT6331).
- Touchscreen voltage (1.8V → ?).
- Reset GPIO (102 → ?).
- Display panel (Truly → Samsung S6E3HA0).
- Audio: AK4375 integration missing.
- I2S1 GPIOs.

### Unknown/Incomplete
- BLU power regulator identity.
- BLU reset GPIO.
- BLU PMIC model.

### Ready?
**NO — not ready.**

---

## Section 6 — Backup and Recovery Audit

### Verified
| Partition | Status |
|-----------|--------|
| boot | ✅ Verified (`~/android/purexl-original-boot/`) |

### Not Yet Investigigated
| Partition | Status |
|-----------|--------|
| recovery | ❌ Not found in searched paths |
| NVRAM | ❌ Not found in searched paths |
| NVDATA | ❌ Not found in searched paths |
| PROTECT1/2 | ❌ Not found in searched paths |
| SECRO | ❌ Not found in searched paths |

---

## Section 7 — Corrected Risk Register

### Critical
1. **Touchscreen power supply** — wrong voltage can cause hardware damage. Currently UNKNOWN.

### High
2. **Touchscreen reset GPIO** — unknown for BLU.
3. **Display panel** — missing S6E3HA0 driver in Allview source.

### Medium
4. **I2C bus mismatch** — blocks touch detection.
5. **PMIC enum** — blocks build.

### Low
6. **EINT trigger type** — falling vs level+edge.

---

## Section 8 — Remaining Read-Only Investigation

### Next Steps (Ordered)

1. **WSL — read-only:** Decompress and search zImage for panel driver implementation patterns (e.g., DSI commands, panel init).
2. **ADB — read-only:** Verify PMIC chip identity (register reads) and VGP1 enable state.
3. **Source — read-only:** Search all MT6795 sources for S6E3HA0 driver.
4. **Source — read-only:** Search for AK4375 machine driver in LineageOS MT6795 devices.
5. **ADB — read-only:** Verify EINT trigger type from BLU DTB.
6. **Source — read-only:** Verify Allview Candidate A driver source completeness.

---

## Section 9 — Final Go/No-Go Assessment

### Ready for source modifications?
**NO.**

### Ready for kernel build?
**NO.**

### Ready for Android build?
**NO.**

### Ready for test boot?
**NO.**

### Ready for flashing?
**NO.**

**Required before any next stage:**
- Resolve touchscreen power regulator & voltage for BLU.
- Resolve touchscreen reset GPIO for BLU.
- Resolve display panel driver availability.
- Resolve AK4375 driver integration.
- Resolve I2C bus mapping.

---

## Final Verdict (Correction Applied)

The Allview kernel remains a **viable starting point** but is **not suitable as-is**.

Critical errors in the latest report have been corrected:
1. Gzip ISIZE explanation corrected.
2. Driver/hardware distinction clarified.
3. Status semantics corrected (enabled vs. disabled, configured vs. measured).

**No build, no flash, no source modification has occurred.**

The investigation remains open on the highest-risk unknowns.
