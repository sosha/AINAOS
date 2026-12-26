# Cellular / Phone (CCCI / MDCLDMA) — research plan (#119)

**Status:** gated — post-demo + needs-hardware. DMA register bases are known; the shared-memory carve-out address and modem handshake are not. This note is a plan + gap inventory, not a REA finding.

## What is already known (no hardware session)

| Fact | Value | Source |
|---|---|---|
| DMA register bases | `0x200F0000` + `0x3000`, `0x200E0000` + `0x3000`, `0x1020A000` + `0x1000` (AP_CCIF0) | `stock-runtime.md` §Modem/CCCI, stock DTB `MDCLDMA@...` node |
| md_smem_size | `0x200000` | `stock-runtime.md` §Modem/CCCI |
| `/sys/kernel/ccci/` | exists (`aat`, `boot`, `debug`, `kcfg_setting`, `md_en`, `mdsys1`, `version`) | `stock-runtime.md` §Modem/CCCI |
| Reserved RAM carve-out (stock DTB — **authoritative**) | `reserve-memory-ccci_md1 { no-map; size=<0 0x4200000> (66 MB); alignment=<0 0x2000000> (32 MiB); alloc-ranges=<0 0x40000000 0 0xc0000000>; }` — `rea-work/boot_dtb.dts:148-153`, extracted from `reference/firmware/boot.img` @`0x62517f` | stock boot.img DTB (direct, 2026-12-16) |
| Reserved RAM carve-out (BSP DTSI source) | `size=<0 0x5200000>` (82 MB) — `mt6795.dtsi:147-153` | `reference/lineage-kernel/arch/arm64/boot/dts/mt6795.dtsi` (direct) — **differs from stock: 82 vs 66 MB** |
| MDCLDMA node (stock DTB) | `MDCLDMA@0x200F0000`: reg AP/MD CLDMA + AP CCIF as in stock-runtime; `interrupts=<0 0xea 0x4>, <0 0x8c 0x8>, <0 0xe9 0x2>` (234/140/233); `md_smem_size=<0x200000>` — `rea-work/boot_dtb.dts:1471-1481` | stock boot.img DTB (direct) |
| MD32 firmware | `md32_d/p.bin` in vendor tree, booted even in charger mode via `/sys/class/misc/md32/md32_boot` | `factory-init.md` §4 |
| Reserved RAM carve-out (runtime) | **runtime address still unconfirmed** — DTS gives size/alignment/alloc-range, not the chosen base; stock `/proc/iomem` shows no modem range | `stock-runtime.md` §Modem/CCCI |

## What #119 must produce (hardware session, user's #137 track)

1. Confirm the shared-memory carve-out on this unit: **stock DTB says 66 MB (`0x4200000`)**, 32 MiB aligned within `0x40000000..0x100000000`; the BSP DTSI's 82 MB is a different build's value — use stock for AINAOS reservations. Runtime base still needs iomem/DTB-live check.
2. Modem boot handshake and AP_CCIF0 mailbox protocol (`lk.bin`/`stock kernel` ccci driver disassembly).
3. AT command channel, voice call, SMS/LTE paths (large protocol stack — treat as multi-month research).
4. One `docs/hardware/ccci.md` note citing `file:line` evidence.

## Blocked by

- `needs-hardware`; `priority/post-demo`; calls/SMS/LTE explicitly deferred in `docs/archive/PLAN-2026-11-28.md` §3.2.
