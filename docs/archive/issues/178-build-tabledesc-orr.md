# #178 (Bugfix) — `TABLE_DESC_ATTR` ORR immediate out of range

## Problem
`make PLATFORM=mt6795` fails in `hal/mmu_hal.S` with:

```
Error: immediate out of range at operand 3 -- `orr x24,x0,#TABLE_DESC_ATTR'
```

Occurs at lines 932, 946, 973, 1181, 1227 (and the `x21`/`x22` variants).

The constant `TABLE_DESC_ATTR` (`0x1C3`) is not encodable as an AArch64 rotated‑12‑bit ORR immediate. The assembler rejects the `orr <Xd>, <Xn>, #imm` form.

## Fix
Replace each `orr x*, x*, #TABLE_DESC_ATTR` with a register‑based ORR:

```asm
movz x25, #0x1C3
orr  x24, x0, x25
str  x24, [x22, x23, lsl #3]
```

Apply at:
- `hal/mmu_hal.S:932` — first L0 table descriptor
- `hal/mmu_hal.S:946` — L1 missing path
- `hal/mmu_hal.S:973` — L2 missing path
- `hal/mmu_hal.S:1181` — L1 update path (`orr x24, x21, ...`)
- `hal/mmu_hal.S:1227` — L2 block descriptor update (`orr x23, x22, ...`)

After patch, rebuild:

```bash
make clean
make CROSS_COMPILE=aarch64-linux-gnu- PLATFORM=mt6795
```

## Acceptance
- `build/ainaos.mt6795.nosym.elf` links successfully.
- No `Error: immediate out of range` from `hal/mmu_hal.S`.
