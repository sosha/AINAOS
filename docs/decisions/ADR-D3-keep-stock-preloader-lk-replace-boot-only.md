# ADR D3 — Keep stock preloader and LK; replace only `boot`

**Status:** Accepted  
**Source:** PLAN-2026-11-28 decision log  

## Context
The BLU Pure XL's boot chain is: BootROM → preloader (in eMMC boot0) → LK (Little Kernel, in the `lk` partition) → `boot` partition (kernel image). Replacing preloader or LK risks a hard brick (no recovery without the original preloader).

## Decision
AINAOS replaces only the `boot` partition with its own payload image. The stock preloader and stock LK are kept intact on the device.

## Rationale
Lowest brick risk. The stock preloader and LK already initialize DRAM, eMMC, the panel, and modem clocks; reusing them lets AINAOS focus on the payload contract at `0x40080000` (see `docs/hardware/truth/boot-entry.md` and `docs/hardware/truth/lk-notes.md`).

## Consequences
- Payload entry address fixed at `0x40080000` (LK's `boot_arm64` jump target).
- Payload must be packaged as an Android boot image (`tools/mkbootimg.py`, `make bootimg`).
- Full device backups (`backups/stock-20261130/`) must exist before any flash — see `docs/evidence/device-backup-manifest.txt`.
- LK disassembly notes live in `docs/hardware/truth/lk-notes.md`; boot entry contract in `docs/hardware/truth/boot-entry.md`.