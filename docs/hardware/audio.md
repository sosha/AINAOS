# Audio (AK4375 codec + MT6795 audio) — research plan (#119)

**Status:** gated — post-demo + needs-hardware. Codec + bus are known; the register map and clocking are not. This note is a plan + gap inventory, not a REA finding.

## What is already known (no hardware session)

| Fact | Value | Source |
|---|---|---|
| Codec | AK4375 | `stock-runtime.md` I2C map |
| I2C bus | I2C4, base `0x11011000`, slave `0x10` (`4-0010`) | `stock-runtime.md` I2C map |
| I2C4 speed | `def_speed` 0x8C (140 kHz) on BLU; Allview reference uses 0x82 | `input.md` (DTB comparison, 2026-11-19 report) |
| Audio subsystem base | `0x11220000` | `PLAN.md` §2.5 MMIO map |

## What #119 must produce (hardware session, user's #137 track)

1. AK4375 register map (power, format, volume, mute) — vendor datasheet + stock audio HAL trace.
2. MT6795 audio programming at `0x11220000`: I2S clocks, DAC enable, speaker/headphone routing.
3. PMIC audio LDOs (VGPx assignments from `lineage-kernel.md` LDO table).
4. One `docs/hardware/audio.md` note citing `file:line` evidence; start with a beep / WAV player path, voice call audio only if the modem works.

## Blocked by

- `needs-hardware`; `priority/post-demo`.
