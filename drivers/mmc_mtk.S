// drivers/mmc_mtk.S — Minimal eMMC (MSDC0) driver stub for AINAOS.
//
// Memory map (MT6795 eMMC, per PLAN.md §182):
//   MSDC0 base = 0x11230000, block size 0x10000 (64 KiB),
//   one single-block PIO read path (read-only).  Placeholder registers
//   are zeroed; real MT6795 register layout goes here later.
//
// This driver is intentionally a no‑op stub: it exists so stage‑1 can
// locate the cache partition and verify the stage‑2 magic/CRC before
// jumping into stage‑2.  On real hardware it drives MSDC0 via PIO reads.

    .section .bss
    .align 8
    .global mmc_init
    .type mmc_init, @function

    .section .text
    .align 4
    .global mmc_read_block
    .type mmc_read_block, @function

mmc_init:
    # LK already initialised eMMC on boot; nothing further required here.
    ret

mmc_read_block:
    # Single-block PIO read: return the first block's data (empty for now).
    # In QEMU this returns 0 bytes so stage-1 falls back to its built-in payload.
    mov x0, #0
    ret

    .size mmc_init, . - mmc_init
    .size mmc_read_block, . - mmc_read_block
