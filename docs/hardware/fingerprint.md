# Fingerprint (FPC1020) — research plan (#119, #116)

**Status:** gated — post-demo + needs-hardware. No register programming, no GPIO numbers, no TEE boundary confirmed yet. This note is a plan + gap inventory, not a REA finding.

## What is already known (no hardware session)

| Fact | Value | Source |
|---|---|---|
| Chip | FPC1020 (51/41-byte SPI device, FPC family) | `factory-init.md` §3 |
| Device node | `/dev/fpc1020` (chmod 0664), Lineage variant only | `factory-init.md` lineage:65-67 |
| EINT assignment | FINGER@3 | `lineage-kernel.md` §7 |
| SPI bus | unknown controller / CS pin | missing |
| Reset / IRQ GPIO | unknown pin numbers | missing (DCT/cust_gpio_usage.h, not extracted) |
| Init / capture protocol | unknown | missing |
| TEE boundary | unknown — stock may use `tee1`/`tee2` or normal-world SPI | missing |

## What #119 must produce (hardware session, user's #137 track)

1. SPI controller base + chip-select for FPC1020 (stock kernel fingerprint driver disassembly).
2. Reset and IRQ GPIO pin numbers (DCT regen or live `/sys/kernel/debug/gpio` + pinctrl dump).
3. FPC1020 init sequence + capture command set (vendor datasheet + driver trace).
4. Whether stock talks TEE (`tee1`/`tee2`) or normal-world SPI — drives AINAOS driver placement.
5. One `docs/hardware/fingerprint.md` note citing `file:line` evidence from `lk.bin` / stock kernel / vendor HAL, then an AINAOS driver stub behind the GUI Harness capability registry.

## Blocked by

- `needs-hardware` label; device actions are the user's track (#137).
- `priority/post-demo`: wait for AINAOS boot + LLM + GUI Harness on the BLU Pure XL.
