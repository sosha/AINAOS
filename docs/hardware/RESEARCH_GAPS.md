# Research Gaps — BLU Pure XL Independent OS Research

## Gaps Resolved by Investigation #1

| Gap ID | Description | Resolution |
|--------|-------------|------------|
| RAM-1 | Does `/proc/cmdline` specify RAM size? | No explicit `mem=`, `cma=`, or `reserved_mem=`. **UNKNOWN** |
| RAM-2 | Can we establish complete DDR start/end? | Not from `/proc/iomem` alone; two System RAM regions reported but full DDR extent unknown. **UNKNOWN** |
| RAM-3 | Are reserved-memory regions identifiable? | No reserved regions in `/proc/iomem`; no `cma=` in cmdline. **UNKNOWN** |
| RAM-4 | Framebuffer/GPU/DMA reservations? | `vram=67108864` in cmdline indicates FB size but no physical address. **UNKNOWN** |
| PT-1 | Does by-name directory exist at documented path? | **CONFIRMED** — exists at `/dev/block/platform/mtk-msdc.0/by-name/` |
| PT-2 | Do by-name links agree with GPT inventory? | **CONFIRMED** — all 18 symlinks resolve to matching mmcblk0pN |

---

## Gaps Resolved by Investigation #2 (Stock DTB Extraction)

| Gap ID | Description | Resolution |
|--------|-------------|------------|
| MEM-1 | Full DDR bank start/end addresses | DTB `memory@00000000` reg = `0x40000000` size `0x1e800000` (ends `0x5e7fffff`). **PARTIAL** — contradicts `/proc/iomem` which reports two System RAM regions (`0x40000000–0xebffffff` + `0xf0200000–0xf1fbffff`). Neither alone gives full DDR extent. **UNKNOWN** (needs `/proc/meminfo` or full iomem). |
| MEM-2 | Framebuffer physical address | Not present in DTB; no `chosen` node with `linux,fb-base`. **UNKNOWN** |
| MEM-3 | DMA coherent pool (CMA) location | DTB has `reserved-memory` node (`reserve-memory-ccci_md1`) with alloc‑ranges `0x40000000–0xc0000000` but no explicit CMA carve‑out. **UNKNOWN** |
| MEM-4 | SRAM / TCM base & size | Not in DTB; `E3TCM@0x1000C000` present but size unclear. **UNKNOWN** (needs LK disassembly). |
| MEM-5 | GPU / Mali MMIO ranges | No GPU node in DTB. **UNKNOWN** |
| MEM-6 | Secure world (ATF/TEE) memory carveout | DTB has `MOBICORE` node (Trustonic MobiCore) with interrupt; no explicit `reserved-memory` for TEE. **UNKNOWN** |
| DTB-1 | S6E3HA0 display panel node | **ABSENT** from DTB. No panel node with compatible `samsung,s6e3ha0`. **UNKNOWN** (must infer from LK strings + cmdline). |
| DTB-2 | Synaptics RMI4 touchscreen node | **PARTIAL**: Only interrupt node `touch-panel@6` under EINTC (EINT6 falling edge). No I²C node in DTB. **UNKNOWN** (I²C bus/address must come from runtime). |
| DTB-3 | AK4375 audio DAC node | **CONFIRMED**: `ak4375-codec@0x10` on I2C4 (`0x11011000`), compatible `dac,ak4375`. |
| DTB-4 | MT6795 clock/reset controller nodes | **CONFIRMED**: `CKSYS@0x10000000`, `INFRACFG_AO@0x10001000`, `PERICFG@0x10003000`, `APMIXED@0x10209000`, `CPUXGPT@0x10002000`, `APXGPT@0x10008000`, etc. |
| DTB-5 | GPIO controller node(s) | **CONFIRMED**: `GPIO@0x10005000`, `GPIO1@0x1020c000`, `fpga_gpio@0x10001e84`. |
| DTB-6 | USB PHY / xHCI node | **CONFIRMED**: `USB3@0x11270000` (reg-names `ssusb_base`, `ssusb_sif`, `ssusb_sif2`), `USB3_XHCI@0x11270000`. |

---

## Gaps Remaining (Prioritized)

### Memory / Physical Address Map

| ID | Gap | Required Evidence | Investigation |
|----|-----|-------------------|---------------|
| MEM-1 | Full DDR bank start/end addresses | `/proc/meminfo` (MemTotal), stock kernel `arch/arm64/mm/init.c`, DTB `memory` node | Investigation #5 (ADB `/proc/meminfo`) |
| MEM-2 | Framebuffer physical address | DTB `chosen` node (`linux,fb-base` / `linux,fb-size`) or kernel `arch/arm64/mm/dma.c` | Investigation #3 (LK disassembly) or kernel source |
| MEM-3 | DMA coherent pool (CMA) location | DTB `reserved-memory` node or `cma=` cmdline (absent) | Investigation #5 (kernel source) |
| MEM-4 | SRAM / TCM base & size | Stock DTB or LK disassembly (`lk.bin` platform_init) | Investigation #3 (LK disassembly) |
| MEM-5 | GPU / Mali MMIO ranges | Stock DTB (absent) or `/proc/iomem` full listing | Investigation #3 (LK) or kernel source |
| MEM-6 | Secure world (ATF/TEE) memory carveout | DTB `reserved-memory` + `tee` node; LK SMC arguments | Investigation #3 (LK) + ATF source |

### Device Tree / Hardware Nodes

| ID | Gap | Required Evidence | Investigation |
|----|-----|-------------------|---------------|
| DTB-1 | S6E3HA0 display panel node | DTB panel node with compatible, timing, power supply | Investigation #3 (LK strings + `videolfb` init) |
| DTB-2 | Synaptics RMI4 touchscreen node | DTB i2c bus 2 address 0x20, interrupt EINT6 | Investigation #3 (LK disassembly) or kernel source |
| DTB-4 | MT6795 clock/reset controller nodes | DTB `mtk,syscirq`, `topckgen`, `infracfg`, `pll` nodes | Investigation #3 (LK PLL/clock init) |
| DTB-5 | GPIO controller node(s) | DTB `mtk,gpio` node(s) for reset/interrupt lines | Investigation #3 (LK GPIO init) |
| DTB-6 | USB PHY / xHCI node | DTB `usb@11270000` / `xhci` node | Investigation #3 (LK USB init) |

### Boot Chain / LK

| ID | Gap | Required Evidence | Investigation |
|----|-----|-------------------|---------------|
| LK-1 | Exact UART base used by LK | LK disassembly around platform_init / SMC | Investigation #3 (LK disassembly) |
| LK-2 | LCD init sequence in LK | LK disassembly; string xrefs for `videolfb` / `lcmname` | Investigation #3 (LK disassembly) |
| LK-3 | MCUCFG / INFRACFG / TOPCKGEN register writes before SMC | LK disassembly at 0x21244–0x216b8 | Investigation #3 (LK disassembly) |
| LK-4 | SMC 0x82000200 argument layout | LK disassembly at 0x216b8; ATF source | Investigation #3 (LK) + ATF source |
| LK-5 | Secondary core parking / PSCI calls | LK `blx 0x2190c`, `blx 0x26b4`; stock DTB PSCI method | Investigation #3 (LK) |

### Kernel / Driver Compatibility

| ID | Gap | Required Evidence | Investigation |
|----|-----|-------------------|---------------|
| DRV-1 | Touchscreen reset GPIO number / regulator | Stock kernel `drivers/input/touchscreen/rmi4/`, DTB | Investigation #4 (kernel source + DTB) |
| DRV-2 | Power rail for touchscreen (VGP1 not established) | DTB `regulator` nodes, kernel `regulator_get()` | Investigation #4 (kernel + DTB) |
| DRV-3 | Display panel power sequence | DTB panel node, LK `videolfb` init | Investigation #3 + #4 |
| DRV-4 | MIPI DSI controller base / lanes | DTB `dsi@10280000` or similar; LK DSI init | Investigation #3 (LK) + #2 (DTB) |
| DRV-5 | Camera / ISP nodes | DTB camera nodes | Investigation #2 (DTB) |

---

## Safety-Critical Gaps (Must Resolve Before Any Write)

| ID | Gap | Risk if Wrong |
|----|-----|---------------|
| SAF-1 | Identify preloader / boot0 / boot1 / NVRAM / NVDATA / SECRO partitions to avoid | Brick device |
| SAF-2 | Confirm write-protect status of boot areas | Corrupt bootloader |
| SAF-3 | Verify partition GUID / GPT write-protect bits | Overwrite critical partitions |
| SAF-4 | Identify hardware watchdog register | Lockup/panic on first boot |

---

## Next Investigations (Priority Order)

1. **Investigation #3: LK UART/Display/MMIO Disassembly** — Full disassembly of `lk.bin` platform_init, SMC handoff, and peripheral init code.
2. **Investigation #4: Stock Kernel Source Inspection** — Cross-reference Allview X2 Xtreme / Gionee MT6795 kernel sources for driver init sequences.
3. **Investigation #5: `/proc/meminfo` and Full `/proc/iomem`** — Capture live kernel memory info for full DDR boundaries.
4. **Investigation #6: ATF / TEE Analysis** — Examine `trustzone.bin` and `mt6795_atf_release_pad.img` for secure world handoff details.

---

*All gaps are evidence‑based; no assumptions were introduced. The DTB extraction (Investigation #2) resolved several device‑tree gaps but highlighted new discrepancies (memory map, missing panel node).*