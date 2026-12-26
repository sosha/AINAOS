# Fingerprint (FPC1020) — #119, #116

**Status:** still hardware-gated. The Gionee BSP cust tree (`gionee6795_lwt_l1/`) contains **no fingerprint driver at all** — the tree confirms the chip is Gionee-specific and absent from this reference kernel, so it cannot be the source of FPC1020 facts. No new `file:line` evidence was obtained from the BSP for this subsystem; everything below is retained from factory/runtime observation and remains stock-kernel/VENDOR-HAL-gated.

## Direct evidence

### Stock DTB (2026-12-16) — FINGER EINT details
From `rea-work/boot_dtb.dts` (stock `boot.img` DTB extraction, see `audio.md`):
```
FINGER@3 { compatible = "mediatek, FINGER-eint"; interrupt-parent = <0x0a>;
           interrupts = <0x03 0x02>; debounce = <0x03 0x00>; };
```
(`boot_dtb.dts:318-322`). So FPC1020's EINT is **EINT 3, trigger 0x02 (edge)**, debounce **0** (immediate). Physical GPIO number still DCT-gated — the DTB has no pinctrl overlay for it.

### Tree-gap evidence (from BSP)

- No `fpc`/`fingerprint`/`fpc1020` source or config token anywhere under `reference/lineage-kernel` (full-tree grep). `x2xtreme_defconfig` has no FPC token. → **The Lineage reference kernel does not ship the fingerprint driver; the stock Gionee kernel/vendor HAL is the only source.**
- `reference/lineage-kernel` is not git-tracked (`/reference/` is in `.gitignore`) — evidence is read-only desk material; nothing is committed.

## What is already known (no hardware session) — retained

| Fact | Value | Source |
|---|---|---|
| Chip | FPC1020 (51/41-byte SPI device, FPC family) | `factory-init.md` §3 |
| Device node | `/dev/fpc1020` (chmod 0664), Lineage variant only | `factory-init.md` lineage:65-67 |
| EINT assignment | FINGER@3, trigger edge (0x02), debounce 0 | `lineage-kernel.md` §7 + stock DTB `rea-work/boot_dtb.dts:318-322` |
| SPI bus | unknown controller / CS pin | missing |
| Reset / IRQ GPIO | unknown pin numbers | missing (DCT/cust_gpio_usage.h, not extracted) |
| Init / capture protocol | unknown | missing |
| TEE boundary | unknown — stock may use `tee1`/`tee2` or normal-world SPI | missing |

## What #119 must produce (hardware session, user's #137 track)

1. SPI controller base + chip-select for FPC1020 (stock kernel fingerprint driver disassembly — **not in the BSP tree**).
2. Reset and IRQ GPIO pin numbers (DCT regen or live `/sys/kernel/debug/gpio` + pinctrl dump).
3. FPC1020 init sequence + capture command set (vendor datasheet + driver trace).
4. Whether stock talks TEE (`tee1`/`tee2`) or normal-world SPI — drives AINAOS driver placement.
5. One `docs/hardware/fingerprint.md` note citing `file:line` evidence from `lk.bin` / stock kernel / vendor HAL, then an AINAOS driver stub behind the GUI Harness capability registry.

## Blocked by

- `needs-hardware` label; device actions are the user's track (#137).
- No in-tree driver source in the reference kernel (confirmed gap above).
- `priority/post-demo`: wait for AINAOS boot + LLM + GUI Harness on the BLU Pure XL.
