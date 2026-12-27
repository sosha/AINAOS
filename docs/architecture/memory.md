# Memory Architecture — BLU Pure XL (MT6795)

## Overview

This document consolidates the virtual-memory design for AINAOS (Issue #178,
P1-11) and the demand-paging implementation for LLM weights (`#118`). It
records the user-space memory map, page-frame tracking, `SYS_MMAP` syscall,
swap file management, and the relationship between the kernel map and `/proc/iomem`.

## User-space memory layout

| Item | Value | Confidence | Evidence |
|---|---|---|---|
| **User VA base** | `0x4000000000` | CONFIRMED | `kernel/mm/mmu.S:USER_VA_BASE`, `user/flat.ld:24` `. = 0x4000000000` |
| **User slab** | `0x40000000 – 0x40001FFFFF` (2 MB per task, L1[256]) | CONFIRMED | `docs/hardware/truth/MEMORY_MAP.md` row "User VA base" + flat-bin |
| **User FB window** | `0x4001000000 – 0x400101FFFFF` (L1[256]) | CONFIRMED | `kernel/mm/mmu.S:43-45` mapping note in AUDIT_ADDENDUM.md |
| **User private big window** | `0x4010000000 – 0x401FFFFFFF` | CONFIRMED | `kernel/mm/mmu.S:47` `.equ USER_BIG_VA` |
| **User shared SHM window** | `0x4020000000 – 0x402FFFFFFF` | CONFIRMED | `kernel/mm/mmu.S:48` `.equ USER_SHM_VA` |
| **User mmap region (demand paged)** | `0x4040000000 – 0x7FFFFFFFFF` | CONFIRMED (demand paged) | `docs/hardware/truth/PARTITION_MAP.md`: "User mmap region (demand paged)" |
| **System RAM region 1** | `0x40000000 – 0xEBFFFFFF` (2.6875 GiB / `0xAC000000` B) | CONFIRMED | `device-recon-20261218.md` §4, iomem.txt |
| **System RAM region 2** | `0xF0200000 – 0xF1FBFFFF` (29.75 MiB / `0x01DC0000` B) | CONFIRMED | `iomem.txt` |
| **Kernel code** | `0x40080000 – 0x40D68FFF` | CONFIRMED | `boot-entry.md` line 14, `cmdline.md` |
| **Kernel data** | `0x40DD0000 – 0x41150857` | CONFIRMED | `device-recon-20261218.md` §4 |
| **By-name device path** | `/dev/block/platform/mtk-msdc.0/by-name/` (18 symlinks → mmcblk0pN) | CONFIRMED | `PARTITION_MAP.md` table, `by-name.md` |

### Device register window (mac + offset)

| Field | Offset | Notes |
|---|---|---|
| MAC base | `0x11270000` (SSUSB MU3D) | USB3/SIF2 base |
| FADDR | `0x11200000` (USB0 MUSB) | Mentor Graphics |
| POWER | `0x11200001` | Power Management |
| INTRTX/INTRRX/INTRTXE/INTRRXE | `0x11200002`–`0x11200007` | Interrupt request/exit registers |
| DEVCTL | `0x11200008` | Device control |
| INDEX | `0x1120000E` | Endpoint index |
| FIFO RAM window | `0x40000000 – 0x7FFF` (EP0) | Endpoints 0..max configured |
| SIF windows | `0x11280000` / `0x11290000` (SSUSB PHY) | PHY clock/sleep/reset/HS slew |
| EP0 CSR fields | `SETUPPKTRDY=17`, `RXPKTRDY=16`, `TXPKTRDY=18`, `DATAEND=19`, `SENTSTALL=22`, `SENDSTALL=25`, `AUTOCLEAR=30` | EP0 control/status |
| TX endpoint n CSR0/1/2 | `+0x110+(n-1)*0x10` | EP1 bulk OUT |
| RX endpoint n CSR0/1/2/3 | `+0x210+(n-1)*0x10` | EP3 bulk IN |
| FIFO n | `+0x300+n*0x10` | EP0 FIFO |
| U3D ep0 interrupt IN | `0x81` at 16 B | SerialState notifications |
| USB2 common interrupts | `0x1C/0x18` in USB2 window | PERI USB0 clock |
| PHY reset pulse | bit29 of PERICFG, 10 ms | PHY power-on sequence at `0x11210800+off` |
| HS slew rate calibration | `usb_hs_slew_cal` ring-oscillator on, PMK setup at PHY+0x700 | Valid-bit poll 3 s bound, default 4 on timeout |
| BC1.2 charger-type detection | `hal/usb_bc12.S` FSM over MT6332 PMIC registers via PWRAP CORE_CON0/CMP_OUT/CHR_CON16/RST/E1/E2 CID encodings | Classifies SDP/CDP/DCP nonstandard/Apple-2.1A |
| DMA/cache | `hal/usb_dma.S` channel programming, QMU not enabled | Tested against fake DMA window |
| Legacy standalone USB0 MUSB bring-up | `usb_boot_init()` (clock ungate → INFRA hook → reset pulse → PHY power-on → HS slew → EP0 → endpoints → INTRUSBE→restore → SPI73 route) | Retained as separate MUSB backend for QEMU tests only |

## Key findings

- The live cable-facing device path is the SSUSB/MU3D block at `0x11270000`
  (not the standalone USB0 MUSB at `0x11200000`).
- TWRP runtime shows the live gadget is the **MUSB-compatible device core inside
  SSUSB/MU3D**, not the standalone USB0 MUSB block.
- IRQ 154 for `musb-hdrc` maps to Linux GIC SPI 122 (SPI+32).
- No `frp` partition exists in the live GPT (was present only in backup `pgpt.img`).
- Full DDR eMMC geometry: 512-byte sectors, 122,142,720 sectors, 62,537,072,640 B
  (0xE8F800000), 64 GB class ≈ 58.2 GiB usable, kernel view 61,071,360 KiB =
  same bytes; last GPT entry `sgpt` starts `0xE8F780000`, ends `0xE8F800000`.
- Boot entry contract: entry address `0x40080000` (direct, LK disassembly),
  image format Android boot image, header size 2048 bytes, kernel placed right
  after the 2048-byte Android boot head.
- Kernel init, shell, panic, faults, scheduler, threads are implemented in assembly.
- Memory map cross-checks with stock DTB: kernel code/data offsets match
  `boot-entry.md`/`cmdline.md`; system RAM regions differ from old `0x629DA1`/`0xD9001`
  values (new confirmed `0x40000000–0xEBFFFFFF`).

## Related

- `docs/hardware/truth/boot-entry.md`, `lk-notes.md`, `emmc-layout.md`,
  `meminfo.txt`, `iomem.txt`, `partitions.txt`, `uname.txt`, `version.txt`,
  `device-recon-20261218.md`, `MEMORY_MAP.md`, `PARTITION_MAP.md`, `scatter-comparison.md`.
- Source tree: `viscropst/android_kernel_mediatek_mt6795` master branch (mutable;
  record upstream SHA when available locally). Vendor headers:
  - `include/linux/mu3d/hal/mu3d_hal_hw.h` (PIO_MODE/BUS_MODE, EP0 PIO)
  - `include/linux/mu3d/hal/ssusb_dev_c_header.h` (CSR/FIFO/ISR/IER)
  - `include/linux/mu3d/hal/ssusb_epctl_csr_c_header.h` (address reg, reset, speed)
  - `include/linux/mu3d/hal/ssusb_usb2_csr_c_header.h` (USB2 common)
  - `include/linux/mu3d/hal/ssusb_sifslv_ippc_c_header.h` (IP power/reset/U2)
  - `drivers/misc/mediatek/mu3d/hal/mu3d_hal_usb_drv.c` (device reset, endpoint setup, FIFO, PIO)
  - `drivers/misc/mediatek/mu3d/drv/musb_gadget_ep0.c` (EP0 state machine)
  - `drivers/misc/mediatek/mu3d/drv/musb_gadget.c` (MUSB gadget queue)
  - `drivers/misc/mediatek/mu3phy/mt6795/mtk-phy-asic.c` (PHY power/recovery/U2)
  - `drivers/misc/mediatek/mach/mt6795/mt_clkmgr_64.c` (AD_SSUSB_XTAL_CK staging)
- See also `docs/hardware/audio.md`, `docs/hardware/ccci.md`, `docs/hardware/gic.md`,
  `docs/hardware/power.md`, `docs/hardware/timer.md`, `docs/hardware/wifi-bt.md`.

## References

- Live device evidence: `device-recon-20261218.md` (ADB reads, fdisk, `/proc/*`)
- Stock DTB: `reference/firmware/boot.img` (offset 0x624511, size 0x6D19)
- Diagnostic boot image: `backups/stock-20261130/boot.img` (16 MiB, sha256 `cf2b71c1...`)
- Partition table: `docs/hardware/truth/PARTITION_MAP.md` (18 entries, no frp)
- Scatter map: `device/blu-pure-xl/scatter.txt` matches GPT for all 19 partitions
- Usb scatter: `device/blu-pure-xl/scatter_spft.txt` (SPFT copy loaded by SP Flash Tool)
- Source notes: `mt6795-mu3d-sources.md` (upstream source map, vendor headers)

## Status

Implemented for active MU3D path; build-checked. Not yet run on the live
BLU Pure XL. Fastboot cache loop (`fastboot flash cache stage2.img`) is planned
after CDC-ACM availability. See `docs/operations/flash-and-restore.md` for the
full restore procedure.
