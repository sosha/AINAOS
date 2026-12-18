# Evidence Register — BLU Pure XL Independent OS Research

## Investigation #1: Live Memory Map, Kernel Command Line, and by-name Verification

**Capture directory:** `research/phase0/investigation-01/`  
**Device:** BLU Pure XL (BLU_PURE_XL, mt6795)  
**Serial:** FAQCJZGYSGQW6HEA  
**Date:** 2026-12-18  

---

### Captured Files

| File | Source | Hash (SHA-256) |
|------|--------|----------------|
| cmdline.md | `adb shell su -c "cat /proc/cmdline"` | D07095446DB69690669774162D37E87C89E56561FC4780A80F70D904FC9C6CE9 |
| iomem.md | `adb shell su -c "cat /proc/iomem"` | B8CA60ED96F5B65BCDA04E142F2F0A4AE116A73A8162886E9EC8F89503F25A99 |
| by-name.md | `adb shell su -c "ls -la /dev/block/platform/mtk-msdc.0/by-name/"` | E4EB9647B784F92C1FB4D76728CD06138E01AA9A2226940517B67019D4C6FF7E |
| capture-log.md | Log of commands/timestamps/exit codes | — |

---

### Findings Summary

| # | Finding | Value | Confidence | Evidence |
|---|---------|-------|------------|----------|
| #1 | Kernel console | ttyMT0,921600n1 | CONFIRMED | cmdline.md |
| #2 | Rootfs | /dev/ram | CONFIRMED | cmdline.md |
| #3 | SoC identifier | androidboot.hardware=mt6795 | CONFIRMED | cmdline.md |
| #4 | Framebuffer | vram=67108864 (64 MiB) | CONFIRMED | cmdline.md |
| #5 | GPT present | gpt=1 | CONFIRMED | cmdline.md |
| #6 | System RAM region 1 | 0x40000000–0xebffffff | CONFIRMED | iomem.md |
| #7 | System RAM region 2 | 0xf0200000–0xf1fbffff | CONFIRMED | iomem.md |
| #8 | Kernel code | 0x40080000–0x40d68fff | CONFIRMED | iomem.md |
| #9 | Kernel data | 0x40dd0000–0x41150857 | CONFIRMED | iomem.md |
| #10 | by-name path exists | /dev/block/platform/mtk-msdc.0/by-name/ | CONFIRMED | by-name.md |
| #11 | by-name links match GPT | All 18 symlinks resolve to mmcblk0pN | CONFIRMED | by-name.md |
| #12 | I2C buses present | I2C0–I2C4 at 0x11007xxx–0x11011xxx | CONFIRMED | iomem.md |
| #13 | USB MMIO present | ssusb_base/sif/sif2 at 0x1127xxxx–0x1129xxxx | CONFIRMED | iomem.md |

---

### Contradictions with Existing Documentation

- **frp partition:** No `frp` by-name link exists in live directory. Confirms `frp` is absent from live GPT (was present only in backup `pgpt.img`).
- **Previous docs listed `/dev/block/platform/mtk-msdc.0/by-name/` as existing:** Confirmed TRUE — path exists and contains all 18 links.
- **Kernel command line:** Matches existing `device-recon-20261218.md` §5 exactly (consistent; no new contradictions).

---

### Gaps Answered / Resolved

| Gap | Resolution |
|-----|------------|
| Does `/proc/cmdline` specify RAM size? | No explicit `mem=`, `cma=`, or `reserved_mem=` present. Resolved: UNKNOWN. |
| Complete DDR start/end? | Not explicitly established from `/proc/iomem` alone. Resolved: UNKNOWN (needs `/proc/meminfo` or DTB). |
| by-name path existence? | Confirmed at documented path `/dev/block/platform/mtk-msdc.0/by-name/`. Resolved: CONFIRMED. |
| by-name links agree with GPT inventory? | Yes — all 18 live symlinks match `device-recon-20261218.md` table. Resolved: CONFIRMED. |

---

### Remaining Unknowns

| Item | Needed Evidence |
|------|-----------------|
| Full DDR bank start/end | `/proc/meminfo` or full `/proc/iomem` dump |
| Framebuffer physical address | DTB `chosen` node or kernel `arch/arm64/mm/*` |
| DMA coherent pool | DTB `reserved-memory` node |
| SRAM / TCM base & size | Stock kernel device tree or LK disassembly |
| GPU MMIO ranges | Stock DTB or `/proc/iomem` full listing |
