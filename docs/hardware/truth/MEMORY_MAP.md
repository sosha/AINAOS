# Memory Map — BLU Pure XL (MT6795 / Helio X10)

## Source Evidence
- **Capture:** `docs/evidence/phase0/investigation-01/iomem.md` (`cat /proc/iomem`)
- **Capture:** `docs/evidence/phase0/investigation-01/cmdline.md` (`cat /proc/cmdline`)
- **Cross-reference:** `docs/hardware/device-recon-20261218.md` §5 / §6
- **DTB Evidence:** `stock_boot_dtb.dtb` (copied to `docs/evidence/phase0/investigation-02/stock_boot_dtb.dtb`)

---

## 1. Device Memory Overview
| Item | Value | Confidence | Evidence |
|------|-------|------------|----------|
| RAM (nominal) | 3 GB | HIGH | Device spec sheet; `/proc/iomem` System RAM region sizes |
| Bootloader link base | 0x41E00000 | CONFIRMED | `r2` reloc entries at 0x270→0x41E00020, 0x274→0x41E00000, 0x278→0x41E42118 |
| Kernel entry | 0x40080000 | CONFIRMED | `boot.img` header kernel_addr; `lk.bin` SMC handoff |
| Ramdisk load addr | 0x44000000 | CONFIRMED | `boot.img` header |
| Second (recovery) load addr | 0x40F00000 | CONFIRMED | `boot.img` header |
| **DTB Memory Node** | `memory@00000000` – `reg = <0x00 0x40000000 0x00 0x1e800000>` | CONFIRMED | DTB decompilation (`stock_boot_dtb.dts`) |
| **Reserved Memory** | `reserve-memory-ccci_md1` – size 0x4200000, alignment 0x2000000, alloc‑ranges 0x40000000–0xc0000000 | CONFIRMED | DTB `reserved-memory` node |

---

## 2. Kernel Command‑Line Findings
**File:** `docs/evidence/phase0/investigation-01/cmdline.md`

```
console=tty0 console=ttyMT0,921600n1 root=/dev/ram vmalloc=496M slub_max_order=0 slub_debug=O androidboot.hardware=mt6795 bootopt=64S3,32N2,64N2 lcm=1-gn_smd_s6e3ha0_wqhd fps=5898 vram=67108864 sbc_flag=0 printk.disable_uart=1 bootprof.pl_t=9574 bootprof.lk_t=2025 boot_reason=4 androidboot.serialno=[redacted-serial] androidboot.bootreason=wdt_by_pass_pwk gpt=1
```

| Parameter | Value | Interpretation | Confidence |
|-----------|-------|----------------|------------|
| console | ttyMT0,921600n1 | Mediatek UART at 921600 baud (early console) | CONFIRMED |
| root | /dev/ram | initramfs root before /system mount | CONFIRMED |
| vmalloc | 496M | Kernel vmalloc region size | CONFIRMED |
| slub_debug | O | SLAB debug output enabled | CONFIRMED |
| androidboot.hardware | mt6795 | SoC platform identifier | CONFIRMED |
| bootopt | 64S3,32N2,64N2 | Bootopt configuration string | CONFIRMED |
| lcm | gn_smd_s6e3ha0_wqhd | Samsung S6E3HA0 WQHD panel | CONFIRMED |
| vram | 67108864 | 64 MiB framebuffer memory | CONFIRMED |
| gpt | 1 | GPT partition table present | CONFIRMED |
| androidboot.serialno | [redacted-serial] | Device serial | CONFIRMED |
| boot_reason | 4 / wdt_by_pass_pwk | Watchdog bypass power key boot reason | CONFIRMED |

**Q1:** Does `/proc/cmdline` specify a RAM size or memory boundary?
**Answer:** No explicit `mem=`, `cma=`, or `reserved_mem=` parameter is present. `vmalloc=496M` specifies vmalloc area size but not physical RAM size.

---

## 3. `/proc/iomem` Region Table
**File:** `docs/evidence/phase0/investigation-01/iomem.md`

| Name | Start | End | Size | Type | Confidence |
|------|-------|-----|------|------|------------|
| System RAM (primary) | 0x40000000 | 0xebffffff | 2.6875 GiB (`0xAC000000` B) | System RAM | CONFIRMED |
| Kernel code | 0x40080000 | 0x40d68fff | — | System RAM (sub‑range) | CONFIRMED |
| Kernel data | 0x40dd0000 | 0x41150857 | — | System RAM (sub‑range) | CONFIRMED |
| System RAM (secondary) | 0xf0200000 | 0xf1fbffff | 29.75 MiB (`0x01DC0000` B) | System RAM | CONFIRMED |
| I2C0 | 0x11007000 | 0x11007fff | 4 KiB | MMIO (I2C) | CONFIRMED |
| I2C1 | 0x11008000 | 0x11008fff | 4 KiB | MMIO (I2C) | CONFIRMED |
| I2C2 | 0x11009000 | 0x11009fff | 4 KiB | MMIO (I2C) | CONFIRMED |
| I2C3 | 0x11010000 | 0x11010fff | 4 KiB | MMIO (I2C) | CONFIRMED |
| I2C4 | 0x11011000 | 0x11011fff | 4 KiB | MMIO (I2C) | CONFIRMED |
| ssusb_base | 0x11270000 | 0x1127ffff | 64 KiB | MMIO (USB) | CONFIRMED |
| ssusb_sif | 0x11280000 | 0x1128ffff | 64 KiB | MMIO (USB) | CONFIRMED |
| ssusb_sif2 | 0x11290000 | 0x1129ffff | 64 KiB | MMIO (USB) | CONFIRMED |

**Q2:** What physical RAM regions does `/proc/iomem` explicitly report?
**Answer:** Two System RAM regions: `40000000‑ebffffff` and `f0200000‑f1fbffff`. Sub‑ranges for kernel code (`40080000‑40d68fff`) and kernel data (`40dd0000‑41150857`) are nested inside the first System RAM region.

**Q3:** Can we establish the complete DDR start and end addresses from the available evidence?
**Answer:** No — HYPOTHESIS/UNKNOWN. `/proc/iomem` reports two System RAM regions but does not explicitly label them "DDR" nor give start/end boundaries of the full DDR bank. The `40000000‑ebffffff` region (2.6875 GiB / `0xAC000000` bytes) and `f0200000‑f1fbffff` (29.75 MiB / `0x01DC0000` bytes) total ~2.72 GiB of confirmed usable System RAM out of the device's 3 GB nominal DDR. Without `mem=`, `reserved_mem=`, or `/proc/meminfo` showing full physical extent, the complete DDR boundaries remain unknown.

**Q4:** Are any reserved‑memory regions identifiable?
**Answer:** None explicitly. No `cma=` or `reserved_mem=` cmdline parameters; no named `reserved` regions appear in `/proc/iomem` output.

**Q5:** Are there indications of framebuffer, GPU, or DMA reservations?
**Answer:** `vram=67108864` (64 MiB) in cmdline → indicates framebuffer allocation but no physical address given in `/proc/iomem`. No GPU or DMA‑specific entries appear in `/proc/iomem`.

---

## 4. Confirmed RAM Boundaries
**The following are confirmed only as `/proc/iomem` report, not as guaranteed full DDR map:**

- System RAM region 1: `0x40000000` – `0xebffffff`
- System RAM region 2: `0xf0200000` – `0xf1fbffff`
- Kernel code occupies `0x40080000` – `0x40d68fff` within region 1

**Do NOT label any additional region as "usable RAM" without further evidence.**

---

## 5. Unresolved Memory‑Map Questions
| Question | Evidence Needed | Confidence |
|----------|-----------------|------------|
| Full DDR bank start/end | `/proc/meminfo` (MemTotal), `/proc/iomem` full dump, or kernel source `arch/arm64/mm/*` | UNKNOWN |
| SRAM / TCM base & size | Stock kernel device tree or LK disassembly | UNKNOWN |
| Framebuffer physical address | DTB `chosen` node or kernel `arch/arm64/mm/dma.c` | UNKNOWN |
| DMA coherent pool location | Kernel cmdline missing `cma=`; check DTB `reserved-memory` | UNKNOWN |
| GPU MMIO ranges | Stock DTB or `/proc/iomem` full listing | UNKNOWN |

---

## 6. File References
- `docs/evidence/phase0/investigation-01/cmdline.md` — raw `/proc/cmdline` capture
- `docs/evidence/phase0/investigation-01/iomem.md` — raw `/proc/iomem` capture
- `docs/evidence/phase0/investigation-01/capture-log.md` — full capture log
- `docs/evidence/phase0/investigation-01/SHA256SUMS.md` — integrity hashes
- `docs/hardware/device-recon-20261218.md` — existing EL/partition evidence
- `docs/hardware/MEMORY_MAP.md` — current file (updated)
- `docs/evidence/README.md` — updated with Investigation #2 findings
- `docs/hardware/RESEARCH_GAPS.md` — updated with Investigation #2 findings