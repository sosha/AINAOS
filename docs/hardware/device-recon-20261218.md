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

---
*Generated 2026-12-18 from live ADB/fdisk. Pre-existing docs superseded where contradicted.*
