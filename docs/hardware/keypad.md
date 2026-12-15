# Keypad — research plan (#119)

**Status:** gated — post-demo + needs-hardware. The register base is known; pinmux/keymap/debounce are not. This note is a plan + gap inventory, not a REA finding.

## What is already known (no hardware session)

| Fact | Value | Source |
|---|---|---|
| Keypad base | `KEYPAD 0x10010000` | `PLAN.md` §2.5 MMIO map |
| `cust_kpd.h` | absent from extracted sources | `PLAN.md` blocked list |
| KP row / RST pin numbers | missing | missing (DCT/cust_gpio_usage.h or live debugfs/probing) |
| Debounce | missing | missing |

## What #119 must produce (hardware session, user's #137 track)

1. KP row pin numbers + reset GPIO (DCT regen or live `/sys/kernel/debug/gpio` + pinctrl).
2. Keymap (`cust_kpd.h` equivalent) + debounce timing.
3. One `docs/hardware/keypad.md` note citing `file:line` evidence.

## Blocked by

- `needs-hardware`; `priority/post-demo`; pinmux/GPIO numbers need DCT regen (`codegen.dws` proven undecodable — see blocked list) or live-device debugfs/probing.
