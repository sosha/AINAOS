# Cellular / Phone (CCCI / MDCLDMA) — research plan (#119)

**Status:** gated — post-demo + needs-hardware. DMA register bases are known; the shared-memory carve-out address and modem handshake are not. This note is a plan + gap inventory, not a REA finding.

## What is already known (no hardware session)

| Fact | Value | Source |
|---|---|---|
| DMA register bases | `0x200F0000` + `0x3000`, `0x200E0000` + `0x3000`, `0x1020A000` + `0x1000` (AP_CCIF0) | `stock-runtime.md` §Modem/CCCI, stock DTB `MDCLDMA@...` node |
| md_smem_size | `0x200000` | `stock-runtime.md` §Modem/CCCI |
| `/sys/kernel/ccci/` | exists (`aat`, `boot`, `debug`, `kcfg_setting`, `md_en`, `mdsys1`, `version`) | `stock-runtime.md` §Modem/CCCI |
| Reserved RAM carve-out (BSP DTSI source) | `reserve-memory-ccci_md1`: `size=<0 0x5200000>` (≈82 MB, `md_size+smem_size`), `alignment=<0 0x2000000>` (32 MiB), `alloc-ranges=<0 0x40000000 0 0xC0000000>` — `mt6795.dtsi:147-153` | `reference/lineage-kernel/arch/arm64/boot/dts/mt6795.dtsi` (direct) |
| MDCLDMA node (BSP DTSI source) | `MDCLDMA@0x200F0000`: `reg=<0x200F0000 0x3000(AP CLDMA), 0x200E0000 0x3000(MD CLDMA), 0x1020A000 0x1000(AP CCIF)>`; `interrupts=<0 234 0x4>, <0 140 0x8>, <0 233 0x2(MD1 WDT)>`; `md_smem_size=<0x200000>` — `mt6795.dtsi:1457-1470` | `reference/lineage-kernel/arch/arm64/boot/dts/mt6795.dtsi` (direct) |
| MD32 firmware | `md32_d/p.bin` in vendor tree, booted even in charger mode via `/sys/class/misc/md32/md32_boot` | `factory-init.md` §4 |
| Reserved RAM carve-out (runtime) | **still unknown on this unit** — `/proc/iomem` exposes no modem range on this kernel; DTSI value above is BSP-source, stock iomem/DTB check needed to confirm | `stock-runtime.md` §Modem/CCCI |

## What #119 must produce (hardware session, user's #137 track)

1. Confirm the shared-memory carve-out on this unit: BSP DTSI `reserve-memory-ccci_md1` (direct source, `mt6795.dtsi:147-153`) claims `alloc-ranges 0x40000000 + 0xC0000000`, 32 MiB aligned, size `0x5200000` — verify against the stock iomem/DTB (BSP tree is not authoritative for the shipped kernel).
2. Modem boot handshake and AP_CCIF0 mailbox protocol (`lk.bin`/`stock kernel` ccci driver disassembly).
3. AT command channel, voice call, SMS/LTE paths (large protocol stack — treat as multi-month research).
4. One `docs/hardware/ccci.md` note citing `file:line` evidence.

## Blocked by

- `needs-hardware`; `priority/post-demo`; calls/SMS/LTE explicitly deferred in `PLAN.md` §3.2.
