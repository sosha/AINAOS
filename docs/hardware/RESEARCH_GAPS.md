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

## Gaps Remaining (Prioritized)

### Memory / Physical Address Map

| ID | Gap | Required Evidence | Investigation |
|----|-----|-------------------|---------------|
| MEM-1 | Full DDR bank start/end addresses | `/proc/meminfo` (MemTotal), stock kernel `arch/arm64/mm/init.c`, DTB `memory` node | Investigation #2 (DTB) or ADB `/proc/meminfo` |
| MEM-2 | Framebuffer physical address | DTB `chosen` node (`linux,fb-base` / `linux,fb-size`) or kernel `arch/arm64/mm/dma.c` | Investigation #2 (DTB extraction) |
| MEM-3 | DMA coherent pool (CMA) location | DTB `reserved-memory` node or `cma=` cmdline (absent) | Investigation #2 (DTB) |
| MEM-4 | SRAM / TCM base & size | Stock DTB or LK disassembly (`lk.bin` platform_init) | Investigation #3 (LK disassembly) |
| MEM-5 | GPU / Mali MMIO ranges | Stock DTB or `/proc/iomem` full listing | Investigation #2 (DTB) |
| MEM-6 | Secure world (ATF/TEE) memory carveout | DTB `reserved-memory` + `tee` node; LK SMC arguments | Investigation #2 (DTB) + #3 (LK) |

### Device Tree / Hardware Nodes

| ID | Gap | Required Evidence | Investigation |
|----|-----|-------------------|---------------|
| DTB-1 | S6E3HA0 display panel node | DTB panel node with compatible, timing, power supply | Investigation #2 (DTB extraction) |
| DTB-2 | Synaptics RMI4 touchscreen node | DTB i2c bus 2 address 0x20, interrupt EINT6 | Investigation #2 (DTB extraction) |
| DTB-3 | AK4375 audio DAC node | DTB i2c node, regulator links | Investigation #2 (DTB extraction) |
| DTB-4 | MT6795 clock/reset controller nodes | DTB `mtk,syscirq`, `topckgen`, `infracfg`, `pll` nodes | Investigation #2 (DTB extraction) |
| DTB-5 | GPIO controller node(s) | DTB `mtk,gpio` node(s) for reset/interrupt lines | Investigation #2 (DTB extraction) |
| DTB-6 | USB PHY / xHCI node | DTB `usb@11270000` / `xhci` node | Investigation #2 (DTB extraction) |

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

1. **Investigation #2: Stock DTB Extraction & Analysis** — Extract DTB from `boot.img`/`recovery.img`, decompile with `dtc`, verify all hardware nodes above.
2. **Investigation #3: LK UART/Display/MMIO Disassembly** — Full disassembly of `lk.bin` platform_init, SMC handoff, and peripheral init code.
3. **Investigation #4: Stock Kernel Source Inspection** — Cross-reference Allview X2 Xtreme / Gionee MT6795 kernel sources for driver init sequences.
4. **Investigation #5: `/proc/meminfo` and Full `/proc/iomem`** — Capture live kernel memory info for full DDR boundaries.
