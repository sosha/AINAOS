# Cellular / Phone (CCCI / MDCLDMA) — research plan (#119)

**Status:** gated — post-demo + needs-hardware. DMA register bases are known; the shared-memory carve-out address and modem handshake are not. This note is a plan + gap inventory, not a REA finding.

## What is already known (no hardware session)

| Fact | Value | Source |
|---|---|---|
| DMA register bases | `0x200F0000` + `0x3000`, `0x200E0000` + `0x3000`, `0x1020A000` + `0x1000` (AP_CCIF0) | `stock-runtime.md` §Modem/CCCI, stock DTB `MDCLDMA@...` node |
| md_smem_size | `0x200000` | `stock-runtime.md` §Modem/CCCI |
| `/sys/kernel/ccci/` | exists (`aat`, `boot`, `debug`, `kcfg_setting`, `md_en`, `mdsys1`, `version`) | `stock-runtime.md` §Modem/CCCI |
| Reserved RAM carve-out | **unknown** — `/proc/iomem` exposes no modem range on this kernel | `stock-runtime.md` §Modem/CCCI |
| MD32 firmware | `md32_d/p.bin` in vendor tree, booted even in charger mode via `/sys/class/misc/md32/md32_boot` | `factory-init.md` §4 |

## What #119 must produce (hardware session, user's #137 track)

1. Shared-memory carve-out physical address (32 MiB aligned, DTS `reserve-memory-ccci_md1` claims `0x40000000..0xC0000000` in `lineage-kernel.md` — not authoritative for this unit).
2. Modem boot handshake and AP_CCIF0 mailbox protocol (`lk.bin`/`stock kernel` ccci driver disassembly).
3. AT command channel, voice call, SMS/LTE paths (large protocol stack — treat as multi-month research).
4. One `docs/hardware/ccci.md` note citing `file:line` evidence.

## Blocked by

- `needs-hardware`; `priority/post-demo`; calls/SMS/LTE explicitly deferred in `PLAN.md` §3.2.
