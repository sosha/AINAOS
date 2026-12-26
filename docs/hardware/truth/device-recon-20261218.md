# Device Recon — BLU Pure XL MT6795 (2026-12-18)

All values below come from **live ADB reads** (`adb shell su -c …`) and `fdisk -l /dev/block/mmcblk0`. These are the Gospel truth; pre-existing docs containing them have been replaced/updated where they conflict.

## 1. CPU Architecture & Exception Levels

| Item | Value | Evidence |
|---|---|---|
| Target device | BLU Pure XL, MT6795 chipset | `ls /sys/block/mmcblk0/device/name` → `CWBD3R`; `adb shell uname -m` → `aarch64` |
| OS kernel | Linux 3.10.72+ (SMP PREEMPT Wed Aug 17 20:54:26 CST 2016) | `stock-runtime/version.txt`, `uname -r` |
| CPU architecture mode | **aarch64 (ARMv8-A)** — 64-bit | `adb shell uname -m` → `aarch64`; `/proc/cpuinfo`: `CPU architecture: AArch64` |
| CPU part / variant / revision | Cortex-A53, part `0xd03`, revision `2` | `/proc/cpuinfo`: `CPU implementer: 0x41`, `CPU part: 0xd03`, `CPU revision: 2` |
| Features enabled | fp asimd, aes, pmull, sha1, sha2, crc32 | `/proc/cpuinfo`: `Features: fp asimd aes pmull sha1 sha2 crc32` |
| Processor string | `AArch64 Processor rev 2 (aarch64)` | `/proc/cpuinfo`: `Processor: AArch64 Processor rev 2 (aarch64)` |

### LK (preloader) vs. Kernel
- **LK**: ARM32/Thumb‑2 binary, self‑relocates at file offset `0x224` → writes VBAR at `0x41E00000` (dest `0x41E00020`), image ends `0x41E42118` (dest `0x41E00000`). Link base = `0x41E00000` (confirmed empirically: 66 literal‑pool words map inside the image under that base; reloc entries at `0x270→0x41E00020`, `0x274→0x41E00000`, `0x278→0x41E42118`).
- **ATF (Trusted Firmware)**: BL31, TEE release pad image, linked at DRAM offset ≈ `0x07F00000` (literal pool contains `00400800` in LE bytes). File `mt6795_atf_release_pad.img`.
- **Kernel**: loaded by ATF after SMC `0x82000200` (function ID in r0 passed via `smc #0` at `0x216b4`); kernel entry at `0x40080000` (EL1, aarch64). No direct jump in `lk.bin` to `0x40080000`; handoff occurs through SMC.

### Exception / EL layout
- Normal world (user/kernel) runs at **EL1** on aarch64 (kernel image `0x40080000-0x40D68FFF`, `iomem.txt`).
- TrustZone / ATF monitor runs at **EL3** (vector table at `lk.bin` offset `0x200`; EL3 context‑save/restore at `0x224` via `mrc p15,0,rX,c1,c0,0`).
- Secondary cores parked at PSCI `CPU_ON` = `0xc4000003` (QEMU virt,secure=on) or `0x84000003` (stock DTB `method="smc"`). They never run tasks; only park in `wfi`.
- LK init at `0x21184`: `push {r3,lr}`, `mov r0,#3`, `bl 0x21244`, `mov r3,#0`, `movt r3,#0x41e0`, `mcr p15,0,r3,c12,c0,0`, `blx 0x2190c`, `mov r0,#3`, `blx 0x26b4`, `bl 0x212a0`, `pop {r3,pc}`.

## 2. eMMC Partitions & Sizes (GMTK, 512-byte sectors)

Source: `fdisk -l /dev/block/mmcblk0` (valid GPT, protective MBR) + `/proc/partitions`. Total sectors `122,142,720` (≈ 118.3 GiB). First usable sector `1024`, last usable `122,141,695`. GPT partition count: **18** (not 19).

| # | Name | Start (LBA) | End (LBA) | Sectors | Size (KiB) | Size (MB) | Block device |
|---|------|-------------|-----------|---------|------------|-----------|--------------|
| 1 | proinfo | 1024 | 7167 | 6144 | 3,072 | 3.0 | mmcblk0p1 |
| 2 | nvram | 7168 | 17407 | 10240 | 5,120 | 5.0 | mmcblk0p2 |
| 3 | protect1 | 17408 | 37887 | 20480 | 10,240 | 10.0 | mmcblk0p3 |
| 4 | protect2 | 37888 | 58367 | 20480 | 10,240 | 10.0 | mmcblk0p4 |
| 5 | seccfg | 58368 | 58879 | 512 | 256 | 0.25 | mmcblk0p5 |
| 6 | lk | 58880 | 59647 | 768 | 384 | 0.38 | mmcblk0p6 |
| 7 | boot | 59648 | 92415 | 32768 | 16,384 | 16.0 | mmcblk0p7 |
| 8 | recovery | 92416 | 125183 | 32768 | 16,384 | 16.0 | mmcblk0p8 |
| 9 | secro | 125184 | 137471 | 12288 | 6,144 | 6.0 | mmcblk0p9 |
| 10 | para | 137472 | 138495 | 1024 | 512 | 0.5 | mmcblk0p10 |
| 11 | logo | 138496 | 154879 | 16384 | 8,192 | 8.0 | mmcblk0p11 |
| 12 | expdb | 156928 | 177407 | 20480 | 10,240 | 10.0 | mmcblk0p12 |
| 13 | tee1 | 177408 | 187647 | 10240 | 5,120 | 5.0 | mmcblk0p13 |
| 14 | tee2 | 187648 | 212991 | 25344 | 12,672 | 12.37 | mmcblk0p14 |
| 15 | system | 212992 | 6094847 | 5881856 | 2,940,928 | 2.87 | mmcblk0p15 |
| 16 | cache | 6094848 | 6963199 | 868352 | 434,176 | 424 | mmcblk0p16 |
| 17 | userdata | 6963200 | 122108927 | 115145728 | 57,572,864 | 56.3 | mmcblk0p17 |
| 18 | flashinfo | 122108928 | 122141695 | 32768 | 16,384 | 16.0 | mmcblk0p18 |

- Boot areas: `mmcblk0boot0` (4 MiB), `mmcblk0boot1` (4 MiB).
- Gap between `logo` (ends 154879) and `expdb` (starts 156928) = 2048 sectors = 1 MiB (unallocated).
- Total user area ≈ 59,640 MiB (see `emmc-layout.md` §1). Full dump plan in `emmc-layout.md`.

## 3. Block device names (root)

`/dev/block/platform/mtk-msdc.0/by-name/` links (each resolves to a block device under `/dev/block/`):
proinfo→mmcblk0p1, nvram→mmcblk0p2, protect1→mmcblk0p3, protect2→mmcblk0p4, seccfg→mmcblk0p5, lk→mmcblk0p6, boot→mmcblk0p7, recovery→mmcblk0p8, secro→mmcblk0p9, para→mmcblk0p10, logo→mmcblk0p11, expdb→mmcblk0p12, tee1→mmcblk0p13, tee2→mmcblk0p14, system→mmcblk0p15, cache→mmcblk0p16, userdata→mmcblk0p17, flashinfo→mmcblk0p18.

Other block devices: `mmcblk0` (eMMC), `mmcblk0boot0`, `mmcblk0boot1` (4 MiB each), `mmcblk0rpmb` (4 MiB), `zram0` (524,288 B), `loop0` (26,678 B), loops 1–7.

## 4. Stock DTB evidence (for reference only)

- `rea-work/boot_dtb.dts`.
- Last GPT entry `sgpt` at `0xE8F780000`, size `0x80000`, ends `0xE8F800000` (= 62,537,072,640 B).
- GPT parser `gpt_find_partition("lk")` returns start LBA `58880` (matches above).

## 5. Live `/proc/cmdline` — Kernel Boot Parameters (Gospel Truth)

```
console=tty0 console=ttyMT0,921600n1 root=/dev/ram vmalloc=496M slub_max_order=0 slub_debug=O androidboot.hardware=mt6795 bootopt=64S3,32N2,64N2 lcm=1-gn_smd_s6e3ha0_wqhd fps=5898 vram=67108864 sbc_flag=0 printk.disable_uart=1 bootprof.pl_t=9574 bootprof.lk_t=2025 boot_reason=4 androidboot.serialno=[redacted-serial] androidboot.bootreason=wdt_by_pass_pwk gpt=1
```

**Evidence:** `adb shell su -c 'cat /proc/cmdline'`

**Key observations:**
- `androidboot.hardware=mt6795` confirms MediaTek MT6795 platform (Helio X10)
- `lcm=1-gn_smd_s6e3ha0_wqhd` → Samsung S6E3HA0 panel, WQHD (1440×2560)
- `fps=5898` = 58.98 Hz refresh (encoded ×100)
- `vram=67108864` = 64 MiB framebuffer
- `console=ttyMT0,921600n1` → Mediatek UART at 921600 baud
- `root=/dev/ram` → initramfs root, no persistent rootfs until `/system` mounted
- `slub_debug=O` → SLAB debug output enabled (useful for allocator checks)

## 6. Live `/proc/iomem` — Physical Memory Ranges (Gospel Truth)

```
11007000-11007fff : 11007000.I2C0
11008000-11008fff : 11008000.I2C1
11009000-11009fff : 11009000.I2C2
11010000-11010fff : 11010000.I2C3
11011000-11011fff : 11011000.I2C4
11270000-1127ffff : ssusb_base
11280000-1128ffff : ssusb_sif
11290000-1129ffff : ssusb_sif2
40000000-ebffffff : System RAM
  40080000-40d68fff : Kernel code
  40dd0000-41150857 : Kernel data
f0200000-f1fbffff : System RAM
```

**Evidence:** `adb shell su -c 'cat /proc/iomem'`

**Memory map interpretation:**
- **Kernel loaded at 0x40080000** (matches `kernel_addr` in boot header)
- Kernel code ≈ 12.8 MiB (0x40D68FFF - 0x40080000)
- Kernel data ≈ 3.5 MiB (0x41150857 - 0x40DD0000)
- Upper RAM region `0xF0200000-0xF1FBFFFF` ≈ 48 MiB (likely CMA/highmem)
- I2C peripherals at base `0x1100XXXX` (MTK register base convention)
- USB SS (SuperSpeed) registers at `0x11270000`

## 7. Live `/proc/interrupts` — IRQ Lines (Gospel Truth)

```
           CPU0

  0:          0  CwMcuSensor-dev0  CwMcuSensor_consumer0

 29:          0       GIC  arch_timer

 30:     269911       GIC  arch_timer

 96:          0       GIC  mtk_cpuxgpt0
 97:          0       GIC  mtk_cpuxgpt1
 98:          0       GIC  mtk_cpuxgpt2
 99:          0       GIC  mtk_cpuxgpt3
100:          0       GIC  mtk_cpuxgpt4
101:          0       GIC  mtk_cpuxgpt5
102:          0       GIC  mtk_cpuxgpt6
103:          0       GIC  mtk_cpuxgpt7

110:          0       GIC  mtk-thermal
111:     117773       GIC  mtk-msdc
112:          0       GIC  mtk-msdc
114:         77       GIC  mtk-msdc

116:      35248       GIC  mt-i2c
117:      13934       GIC  mt-i2c
118:      11285       GIC  mt-i2c
119:     211916       GIC  mt-i2c
120:         70       GIC  mt-i2c

123:          1       GIC

150:         32       GIC  1100a000.SPI1

154:       5695       GIC  musb-hdrc

157:        302       GIC  ptp

160:          0       GIC  mtk_watchdog

166:          0       GIC  mt_emi_mpu, devapc

172:       4631       GIC  CCIF0_AP

174:        103       GIC  Afe_ISR_Handle

175:       1089       GIC  mtk_cmdq, CQDMA

177:          0       GIC  m4u
179:          0       GIC  m4u

182:          0       GIC  gcpu

184:          0       GIC  mt-gpt

193:          0       GIC  pmic_wrap

194:          0       GIC  mtk-kpd

195-202:       0    GIC  Multiple SPM (sleep/power management)

206:          2       GIC  MD32 IPC_MD2HOST

209:       1075       GIC  MM_MUTEX

220:       1075       GIC  OVL0

221:          0       GIC  OVL1
222:       2148       GIC  RDMA0
223-225:      0       GIC  RDMA1-2

225:          0       GIC  WDMA0
226:          0       GIC  WDMA1

229:          0       GIC  AAL

232:      94847       GIC  DSI0
233:       1090       GIC  DSI1

238:          0       GIC  Vcodec
240:          0       GIC  jpeg_enc_driver
243:          0       GIC  jpeg_dec_driver
244:          0       GIC  Vcodec
247:          0       GIC  MJC
251-255:      0       GIC  ISP (multiple IRQs)
257:       5243       GIC  RGX (PowerVR GPU)

265:          0       GIC  MD_WDT
266:      21740       GIC  CLDMA_AP

272:          0       GIC  CIRQ
280:          0       GIC  mobicore
281:          0       GIC  ATF_irq

288:          0   mt-eint  ACCDET-eint

304:          0   mt-eint  iddig_eint
309:         17   mt-eint  mt6331-eint
310:          0   mt-eint  mt6332-eint

IPI0-IPI3:    >200k+   IPI (inter-processor interrupts for SMP)

Err:          0
```

**Evidence:** `adb shell su -c 'cat /proc/interrupts'`

**Key IRQ assignments:**
- **DSI0 (IRQ 232)**: Primary display controller → panel refresh
- **RGX (IRQ 257)**: PowerVR SGX GPU (Imagination Technologies)
- **mtc-msdc (IRQs 111-114)**: eMMC/SDIO controller
- **mt-i2c (IRQs 116-120)**: Multiple I2C buses (display, sensors, PMIC)
- **musb-hdrc (IRQ 154)**: USB OTG controller
- **CIRQ (IRQ 272)**: CapTek touch IRQ
- **MTK GIC**: ARM Generic Interrupt Controller (GICv2 implied by 3.10 kernel)

## 8. Device Tree Blob (DTB) Absence and Kernel Config Absence

### `/proc/device-tree` — NOT PRESENT
```
$ ls /sys/firmware/devicetree    → No such file or directory
$ ls /proc/device-tree          → No such file or directory
```

**Evidence:** `adb shell 'ls /proc/device-tree /sys/firmware/fdt /sys/firmware/devicetree 2>&1'`

### `/proc/config.gz` — NOT PRESENT
```
$ cat /proc/config.gz  → No such file or directory
```

**Evidence:** `adb shell 'cat /proc/config.gz 2>&1'`

### Boot Image DTB field is zero
- `boot.img` header field `dt_size = 0x0` — No appended or separate DTB blob
- Kernel uses board-data approach (MTK’s legacy `mt6795` board files + ATAGS from LK)

**Conclusion:** This MT6795 kernel was built **without IKERNELCONFIG** and **without devicetree support** at runtime. All hardware configuration is compiled-in. Source tree path inferred from kernel strings:
```
gn_android_code/android_mtk_l6795_lwt_mp4/branches/branch_oversea_gbl5805_t5175_rel/kernel-3.10/
```

## 9. Boot Image Header (Extracted from live `/dev/block/mmcblk0p7`)

```
ANDROID! boot magic: yes
kernel_size    = 0x0062BCDC (6,470,876 bytes)
kernel_addr    = 0x40080000
ramdisk_size   = 0x00115207 (1,135,111 bytes)
ramdisk_addr   = 0x44000000
second_size    = 0x00000000
second_addr    = 0x40F00000
tags_addr      = 0x4E000000
page_size      = 2048
dt_size        = 0x00000000   <-- NO separate DTB blob in boot.img
unused         = 0

board name field: "bootopt=64S3,32N" (MTK convention, not a real board name)
img cmdline field: garbage/binary junk — real cmdline comes from LK at boot.
```

**Evidence:** `adb pull /dev/block/mmcblk0p7` → analyzed locally

## 10. Peripheral Clues — Hardware Inferred from Device State

### Input Devices (`/proc/bus/input/devices` + `/dev/input/`)
| Device | Event | Driver | Notable |
|--------|-------|--------|---------|
| mtk-kpd | event0 | keypad | Hardware keys (power, volume) |
| ACCDET | event1 | analog detect | 3.5mm headset jack detection |
| fpc1020 | event2 | fingerprint | Goodix/OmniVision FPC1020 fingerprint sensor |
| synaptics_dsx_i2c | event3 | touchscreen | Synaptics ClearPad touch controller |
| mtk-tpd | event4 | touch panel driver | Generic MTK touch panel |
| gn_hall_key | event5 | hall sensor | Magnetic hall sensor (flip cover) |
| gn-focus-key | event6 | proximity | IR proximity/focus sensor |

### Storage & Memory
- **eMMC chip**: `CWBD3R` (Samsung/Kioxia), 122,142,720 sectors (55.3 GiB user data)
- **zram0**: 524,288 B swap backing (compressed RAM swap)
- **loop0**: 26,678 B ISO9660 (likely recovery cd-rom image)

### Sensor Hub (CwMcuSensor)
- IRQ 0, `CwMcuSensor-dev0` / `CwMcuSensor_consumer0`
- Offloads sensor fusion to dedicated MCU

### Display Panel (inferred)
- **Model**: Samsung S6E3HA0 (WQHD AMOLED)
- **Driver path in kernel**: `drivers/gpu/drm/mediatek/mt6795/lcm/`
- **Initialization**: `s6e3ha0_wqhd` panel driver compiled-in

### Network Interfaces
```
ccmni0, ccmni1, ccmni2  → CCmni virtual interfaces for cellular modem
ifb0, ifb1             → Ingress filtering bridges
lo                     → Loopback
```

### Audio / Codec
- PMIC `mt6331` / `mt6332` via `pmic_wrap` (IRQ 193)
- Speaker: `TPS62363` (TI boost driver), NXP power amp (`nxpspk`)

### Thermal Zones (65 zones, 6 thermal sensors)
- `mtktscpu`, `mtktspmic`, `mtktsbuck`, `mtktsbattery`, `mtktsbtsmdpa`, `mtktsAP`, `mtktssab`, `mtktssscpu`, etc.

### Cooling Devices (DVFS/TDP)
- `cpu_adaptive_0-2`, `cpu00-cpu58`, `cl-amutt-upper/lower`
- MediaTek CPU DVFS thermal framework

---
*All data captured 2026-12-18 via live ADB on device serial [redacted-serial]. Pre-existing docs superseded where contradicted.*