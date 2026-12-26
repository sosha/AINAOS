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

---

## Investigation #2: Stock DTB Extraction and Hardware Analysis

**Capture directory:** `research/phase0/investigation-02/`
**Original DTB path:** `/mnt/d/Documents/AINAOS/blu-xl/docs/reference/stock_boot_dtb.dtb` → copied to `research/phase0/investigation-02/stock_boot_dtb.dtb`
**Device:** BLU Pure XL (BLU_PURE_XL, mt6795)
**Serial:** FAQCJZGYSGQW6HEA
**Date:** 2026-12-18

### Captured Files

| File | Source | Hash (SHA-256) |
|------|--------|----------------|
| stock_boot_dtb.dtb | Copy of original extracted DTB (`blu-xl/docs/reference/stock_boot_dtb.dtb`) | 4e47a0bcb5a000afc66cd78a3dade99fb7dc0747a0010b4bf8e6c23ef2b56519 |
| stock_boot_dtb.dts | Decompiled via `dtc -I dtb -O dts -o stock_boot_dtb.dts stock_boot_dtb.dtb` | ffa8f668cc21d6cf216d179b98f9544b92ec1634b248e5c05d62cce2145d1e29 |
| investigation-02.log | `dtc` output / warnings capture | 0d772d33e72da9247e0790b7dd1b015313356a9a89cea0fd15a1b04148ad650a |
| SHA256SUMS.md | Integrity hashes (relative filenames) | — |

**Verification:** All four copies of the original DTB (`blu-xl/docs/reference`, `rea-work`, `reference/lineage-device-tree/appended`, `research/phase0/investigation-02`) share the identical SHA‑256 hash — provenance confirmed.

### Findings Summary

| # | Finding | Value | Confidence | Evidence |
|---|---------|-------|------------|----------|
| #14 | DTB magic | `0xd00dfeed` (big‑endian) at offset 0 | CONFIRMED | stock_boot_dtb.dtb |
| #15 | DTB structure | Single DTB, v17 (version 40), totalsize 27929 matches file size, one magic position | CONFIRMED | stock_boot_dtb.dtb |
| #16 | DTB memory node | `memory@00000000` reg = 0x40000000 size 0x1e800000 | CONFIRMED | stock_boot_dtb.dts |
| #17 | Reserved memory | `reserve-memory-ccci_md1` size 0x4200000, alignment 0x2000000, alloc‑ranges 0x40000000–0xc0000000 | CONFIRMED | stock_boot_dtb.dts |
| #18 | Discrepancy vs `/proc/iomem` | DTB memory node covers 0x40000000–0x5e7fffff; `/proc/iomem` reports two System RAM regions (`40000000‑ebffffff` + `f0200000‑f1fbffff`) | PARTIAL / CONFIRMED discrepancy | stock_boot_dtb.dts vs iomem.md |
| #19 | CPU nodes | 8 `cpu@0`-`cpu@7` (`arm,cortex-a53`), `enable-method = "mt-boot"`, `cpu-release-addr = 0x40000200` | CONFIRMED | stock_boot_dtb.dts |
| #20 | GIC / PSCI | `interrupt-controller@0x10220000` (`mtk,mt-gic`), PSCI `method = "smc"` | CONFIRMED | stock_boot_dtb.dts |
| #21 | UART | Console `ttyMT0,921600n1` in cmdline; UART node not explicitly listed in DTB warnings | INDICATED | cmdline.md vs stock_boot_dtb.dts |
| #22 | I2C controllers | I2C0–4 at `0x11007000`–`0x11011000` | CONFIRMED | stock_boot_dtb.dts vs iomem.md |
| #23 | Touchscreen | `touch-panel@6` under EINTC, EINT6 falling edge; bus 6, device 2‑0020, address 0x20 (runtime) | CONFIRMED | stock_boot_dtb.dts + runtime evidence |
| #24 | Display | `lcm=1-gn_smd_s6e3ha0_wqhd` (cmdline); `vram=67108864` (64 MiB); no panel node in DTB | CONFIRMED (size) / UNKNOWN (panel DTB node) | cmdline.md vs stock_boot_dtb.dts |
| #25 | Audio | `ak4375-codec@0x10` (`dac,ak4375`) on I2C4 (0x11011000) | CONFIRMED | stock_boot_dtb.dts |

### Contradictions with Existing Documentation

- **frp partition:** No `frp` by-name link exists in live directory. Confirms `frp` is absent from live GPT (was present only in backup `pgpt.img`).
- **Previous docs listed `/dev/block/platform/mtk-msdc.0/by-name/` as existing:** Confirmed TRUE — path exists and contains all 18 links.
- **Kernel command line:** Matches existing `device-recon-20261218.md` §5 exactly (consistent; no new contradictions).
- **Memory map:** DTB memory node (`0x40000000–0x5e7fffff`) does **not** match `/proc/iomem` System RAM regions (`40000000‑ebffffff` + `f0200000‑f1fbffff`). This is a known discrepancy; neither source alone establishes the full DDR bank boundaries.

### Gaps Answered / Resolved

| Gap | Resolution |
|-----|------------|
| Does `/proc/cmdline` specify RAM size? | No explicit `mem=`, `cma=`, or `reserved_mem=` present. Resolved: UNKNOWN. |
| Complete DDR start/end? | Not explicitly established from `/proc/iomem` alone; DTB memory node adds `0x40000000–0x5e7fffff` but contradicts `/proc/iomem`. Resolved: UNKNOWN (needs `/proc/meminfo` or full iomem dump). |
| by-name path existence? | Confirmed at documented path `/dev/block/platform/mtk-msdc.0/by-name/`. Resolved: CONFIRMED. |
| by-name links agree with GPT inventory? | Yes — all 18 live symlinks match `device-recon-20261218.md` table. Resolved: CONFIRMED. |
| DTB memory node? | Confirmed: `0x40000000` size `0x1e800000`. Resolved: CONFIRMED. |
| DTB reserved-memory? | Confirmed: `reserve-memory-ccci_md1`. Resolved: CONFIRMED. |
| UART node in DTB? | Not explicitly listed; `ttyMT0` inferred from cmdline only. Resolved: UNKNOWN (needs LK disassembly). |
| Touchscreen node in DTB? | Only interrupt node `touch-panel@6`; no I²C node present. Resolved: PARTIAL (interrupt only). |

### Remaining Unknowns

| Item | Needed Evidence |
|------|-----------------|
| Full DDR bank start/end | `/proc/meminfo` or full `/proc/iomem` dump |
| Framebuffer physical address | DTB `chosen` node or kernel `arch/arm64/mm/*` |
| DMA coherent pool | DTB `reserved-memory` node exists but alloc‑ranges ambiguous |
| SRAM / TCM base & size | Stock kernel device tree or LK disassembly |
| GPU MMIO ranges | Stock DTB or `/proc/iomem` full listing |
| UART base used by LK | LK disassembly around `platform_init` / SMC |
| Touchscreen reset GPIO / power rail | Stock kernel device tree or LK disassembly |
| GPU / PowerVR / Mali node | Stock DTB (absent) or stock kernel source |
| PMIC / Battery node details | Stock DTB (partial) or stock kernel source |

---

## Investigation #3: Static LK Binary Disassembly & Bring-Up Analysis

**Capture directory:** `research/phase0/investigation-03/`
**Target binary:** `reference/firmware/lk.bin` (271,128 bytes, SHA-256 `acce7deeacd27123f332281cd6cdd706300d82b6e2b80eb0c3cc52abbabfaa0d`)
**Date:** 2026-12-18
**Rules:** Static/offline/read-only only. Original binary preserved.

### Captured Files

| File | Source | Hash (SHA-256) |
|------|--------|----------------|
| lk_full_disasm.txt | `r2 -q -a arm -b 32 -c "pd 500 @ 0x200" lk.bin` | — |
| lk_entry_disasm.txt | `r2 -q -a arm -b 32 -c "pd 500 @ 0x21184" lk.bin` | — |
| lk_afl.txt | `r2 -q -a arm -b 32 -c "aaa; afl" lk.bin` (230 functions) | — |
| provenance_container.md | Analysis report (this workspace) | — |
| find_smc*.py, find_lk_offsets*.py | Helper scripts | — |
| SHA256SUMS.txt | Integrity hash for lk.bin | `acce7deeacd27123f332281cd6cdd706300d82b6e2b80eb0c3cc52abbabfaa0d  lk.bin` |

### Findings Summary

| # | Finding | Value | Confidence | Evidence |
|---|---------|-------|------------|----------|
| #26 | MTK container header | Magic `0x58881688`, version `0x00042118`, sig `LK\x00\x00`, payload offset 0x200 | CONFIRMED | xxd dump |
| #27 | Link base | `0x41E00000` | CONFIRMED | Literal at file offset 0x274 (`ldr r1,[pc,#0x274]`), reloc table |
| #28 | LK entry point | File offset 0x21184 (VA `0x41E21184`) | CONFIRMED | r2 `afl`, disassembly |
| #29 | platform_init | File offset 0x21244 (92 bytes, 7 xrefs) | CONFIRMED | r2 `afl`, disassembly |
| #30 | Secondary-core PSCI calls | `blx 0x2190c`, `blx 0x26b4` at 0x2119c/0x211a0 | CONFIRMED | Disassembly at 0x21184; 0x2190C/0x26B4 are Thumb functions (r2 -b 16 decode) |
| #31 | VBAR write | `mcr p15, 0, r3, c12, c0, 0` with r3=`0x41E00000` at 0x21198 | CONFIRMED | Disassembly |
| #32 | SMC function ID | Literal `0x82000200` at file offset `0x216bc`; loaded via `ldr r0, [0x216BC]` at 0x216AC; `smc 0` executes at FO 0x216B0 (Thumb-2 encoding `70 00 60 e1` = `0xE1600070`) | CONFIRMED | Python search + xxd; no inline SMC opcodes found at 0x216B0, but `smc 0` is an actual Thumb-2 instruction |
| #33 | No inline SMC instruction | **CORRECTED**: No `0xf10000f1` / `0xf7f08000` opcodes found; `smc 0` instruction (Thumb-2 `70 00 60 e1`) exists at FO 0x216B0 (literal `0x82000200` at 0x216BC) | CORRECTED | Audit finding |
| #34 | MSDC0 literal | `0x11230000` at lk.bin offset 0x40294 | CONFIRMED | Prior Investigation #2 |
| #35 | INFRACFG/MCUCFG literal | `0x10200038` at lk.bin offset 0x216b8 | CONFIRMED | Prior Investigation #2 |
| #36 | Kernel entry | `0x40080000` appears at file offsets 0x21182, 0x3ca1f, 0x3ce1f (halfwords) | CONFIRMED | Literal search |
| #37 | r2 function map | 230 functions identified | CONFIRMED | `afl` output |
| #38 | UART strings | `uart`, `serial`, `console` at offsets 0x3aff0, 0x3b079, 0x40e14 | CONFIRMED | String search; data literals only — no init code cross-refs found in disassembly |
| #39 | Display strings | `videolfb`, `lcmname`, `gn_smd_s6e3ha0_wqhd` at offsets 0x2d128, 0x2d1a7, 0x3c594 | CONFIRMED | String search |
| #40 | Framebuffer base | `fb_base` string at 0x2d133 (physical addr UNKNOWN) | STRONGLY INDICATED | Disassembly |

### Remaining Unknowns (from Investigation #3)

| Item | Needed Evidence |
|------|-----------------|
| Full MMIO register xref for all 230 functions | Complete r2 `axt`/`axf` on each MMIO constant |
| UART hardware base/pinmux in LK | Disassembly of UART init path (offsets ~0x3aff0+) |
| LCD init sequence (videolfb/lcmname) | Call graph from LK entry to display init |
| SMC call path (thumb-2 wrapper?) | r2 xrefs to 0x216bc literal + `blx` chains |
| Framebuffer physical address | DTB `chosen` node or kernel source |
| GPU/Mali MMIO ranges | Kernel source or stock DTB |