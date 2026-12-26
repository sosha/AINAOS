# ADR D5 — QEMU-virt HAL for CI

**Status:** Accepted  
**Source:** PLAN-2026-11-28 decision log  

## Context
CI needs a portable test core that does not require hardware.

## Decision
Use QEMU virtual HAL (HAL emulation) for CI builds; keep real hardware only for final validation.

## Rationale
Test the portable core without hardware. QEMU provides a sandbox where assembly-only runtime can be exercised end-to-end.

## Consequences
- `tests/toolchain/run.sh` runs smoke tests inside QEMU when no payload exists.
- Real QEMU capture (`qemu_out.txt`) is ignored locally.
- Build targets include `all`, `build`, `qemu`, `bootimg`, `stage2`, `check`, `test`, `size`, `clean`, `kernshell`, `kshellimg`, `fbhello`.

## Related
- D5 (same as above)
- D7 (freeze blu-xl/ as reference)