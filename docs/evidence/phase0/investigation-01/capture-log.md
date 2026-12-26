# Capture Log — Investigation #1 (Live Memory Map & Kernel Command Line)

**Device:** BLU Pure XL (BLU_PURE_XL, PURE_XL, mt6795, BLU)
**Serial:** [redacted-serial]
**Root via ADB:** yes (`su`)
**Date:** 2026-12-18

---

## A. `/proc/cmdline` (kernel boot arguments)

**Command:**
```pwsh
adb shell su -c "cat /proc/cmdline"
```
**Exit code:** 0 (no error returned)
**Stdout:**
```
console=tty0 console=ttyMT0,921600n1 root=/dev/ram vmalloc=496M slub_max_order=0 slub_debug=O androidboot.hardware=mt6795 bootopt=64S3,32N2,64N2 lcm=1-gn_smd_s6e3ha0_wqhd fps=5898 vram=67108864 sbc_flag=0 printk.disable_uart=1 bootprof.pl_t=9574 bootprof.lk_t=2025 boot_reason=4 androidboot.serialno=[redacted-serial] androidboot.bootreason=wdt_by_pass_pwk gpt=1
```

**Key observations:**
- `androidboot.hardware=mt6795` → MediaTek MT6795 chipset (Helio X10).
- `lcm=1-gn_smd_s6e3ha0_wqhd` → Samsung S6E3HA0 panel, WQHD (1440×2560).
- `fps=5898` → ~58.98 Hz refresh rate.
- `vram=67108864` → 64 MiB framebuffer RAM.
- `root=/dev/ram`, `vmalloc=496M`, `slub_debug=O` (SLAB debug enabled).
- `sbc_flag=0`, `printk.disable_uart=1`.
- `gpt=1` → GPT partition table present.

---

## B. `/proc/iomem` (physical memory map)

**Command:**
```pwsh
adb shell su -c "cat /proc/iomem"
```
**Exit code:** 0
**Stdout:**

| Region | Address |
|-------|---------|
| I2C0 | 11007000-11007fff |
| I2C1 | 11008000-11008fff |
| I2C2 | 11009000-11009fff |
| I2C3 | 11010000-11010fff |
| I2C4 | 11011000-11011fff |
| ssusb_base | 11270000-1127ffff |
| ssusb_sif | 11280000-1128ffff |
| ssusb_sif2 | 11290000-1129ffff |
| System RAM | 40000000-ebffffff |
| Kernel code | 40080000-40d68fff |
| Kernel data | 40dd0000-41150857 |
| System RAM (second region) | f0200000-f1fbffff |

**Analysis:**
- Two contiguous System RAM regions: `40000000-ebffffff` and `f0200000-f1fbffff` (≈ 16 GiB total, matching 3 GB usable + overhead).
- Reserved MMIO ranges: I2C buses at 1100xxxx–1101ffff, USB base/sif at 1127xxxx–1129ffff.
- Kernel code/data at `40080000-40d68fff` and `40dd0000-41150857` (EL1 kernel image starts at `0x40080000`).
- No explicit DDR start/end boundaries reported in `/proc/iomem`; only named regions. Treat as kernel resource map.

---

## C. By‑name directory listing (`/dev/block/platform/mtk-msdc.0/by-name/`)

**Command:**
```pwsh
adb shell su -c "ls -la /dev/block/platform/mtk-msdc.0/by-name/"
```
**Exit code:** 0
**Stdout (lines 1‑18):**

```
lrwxrwxrwx root     root              2026-12-18 01:11 boot -> /dev/block/mmcblk0p7
lrwxrwxrwx root     root              2026-12-18 01:11 cache -> /dev/block/mmcblk0p16
lrwxrwxrwx root     root              2026-12-18 01:11 expdb -> /dev/block/mmcblk0p12
lrwxrwxrwx root     root              2026-12-18 01:11 flashinfo -> /dev/block/mmcblk0p18
lrwxrwxrwx root     root              2026-12-18 01:11 lk -> /dev/block/mmcblk0p6
lrwxrwxrwx root     root              2026-12-18 01:11 logo -> /dev/block/mmcblk0p11
lrwxrwxrwx root     root              2026-12-18 01:11 nvram -> /dev/block/mmcblk0p2
lrwxrwxrwx root     root              2026-12-18 01:11 para -> /dev/block/mmcblk0p10
lrwxrwxrwx root     root              2026-12-18 01:11 proinfo -> /dev/block/mmcblk0p1
lrwxrwxrwx root     root              2026-12-18 01:11 protect1 -> /dev/block/mmcblk0p3
lrwxrwxrwx root     root              2026-12-18 01:11 protect2 -> /dev/block/mmcblk0p4
lrwxrwxrwx root     root              2026-12-18 01:11 recovery -> /dev/block/mmcblk0p8
lrwxrwxrwx root     root              2026-12-18 01:11 seccfg -> /dev/block/mmcblk0p5
lrwxrwxrwx root     root              2026-12-18 01:11 secro -> /dev/block/mmcblk0p9
lrwxrwxrwx root     root              2026-12-18 01:11 system -> /dev/block/mmcblk0p15
lrwxrwxrwx root     root              2026-12-18 01:11 tee1 -> /dev/block/mmcblk0p13
lrwxrwxrwx root     root              2026-12-18 01:11 tee2 -> /dev/block/mmcblk0p14
lrwxrwxrwx root     root              2026-12-18 01:11 userdata -> /dev/block/mmcblk0p17
```

**Resolution mapping (by‑name → block device):**
- boot → mmcblk0p7, cache → p16, expdb → p12, flashinfo → p18, lk → p6, logo → p11, nvram → p2, para → p10, proinfo → p1, protect1 → p3, protect2 → p4, recovery → p8, seccfg → p5, secro → p9, system → p15, tee1 → p13, tee2 → p14, userdata → p17.

This matches the existing GPT inventory (18 entries).

---

## D. Partition count verification

- **GPT parser result:** `gpt_find_partition("lk")` returns start LBA `58880` (matches table row 6).
- **Total sectors:** 122,142,720 (valid GPT, protective MBR).
- **Usable range:** 1024 – 122,141,695 (first usable sector 1024, last usable 122,141,695).
- **Partition count:** **18** (not 19; frp removed from live GPT).

---

## E. Errors / issues

No errors observed on any command. All three captures completed successfully.