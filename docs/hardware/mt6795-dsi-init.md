# MT6795 DSI host / MIPI TX-PHY init — research notes (#40)

Status: **partial**. Register bases and the PMIC power-on sequence
are recovered from the stock kernel (method in
`docs/hardware/s6e3ha0-init.md` — same kallsyms decode, VA↔fileoff
delta `+0x80000`). The DSI host register tables (video timing, PHY
PLL programming in `DSI_PHY_clk_setting`/`DSI_PHY_TIMCONFIG`) are
located but not yet transcribed; next steps at the bottom.

## Register bases (stock DTB, see s6e3ha0-init.md)

| Block | Base |
|---|---|
| DSI0 | 0x1401B000 |
| DSI1 | 0x1401C000 |
| MIPI_TX0 (PHY) | 0x10215000 |
| MIPI_TX1 (PHY) | 0x10216000 |
| DISP_OVL0 / RDMA0 | 0x1400C000 / 0x1400E000 |

Panel on this device is DSI0 (single DSI, command mode — the
`s6e3ha0` init sequence in s6e3ha0-init.md uses DCS short writes).

## DSI/PHY symbol map (stock kernel, VA − 0xFFFFFFC000000000)

| Symbol | VA rel. | Role |
|---|---|---|
| `ddp_dsi_init` | 0x584DA8 | DSI init entry (wrapper) |
| `ddp_dsi_power_on` | 0x589124 | PMIC rails + clocks (below) |
| `ddp_dsi_power_off` | 0x588E94 | inverse |
| `ddp_dsi_config` | 0x58D2EC | register config dispatch |
| `ddp_dsi_deinit` | 0x57CC74 | |
| `DSI_Config_VDO_Timing` | 0x58392C | video timing regs |
| `DSI_PHY_clk_setting` | 0x585688 | PHY PLL/clock setup |
| `DSI_PHY_TIMCONFIG` | 0x5878B8 | PHY timing parameters |
| `DSI_PHY_clk_switch` | 0x588A64 | |
| `ddp_dsi_set_lcm_utils` | 0x57D130 | fills the lcm_util_funcs table (192 B, copied by `lcm_set_util_funcs`) |
| `Panel_Master_dsi_config_entry` | 0x5B816C | DSI config dispatch table/function |

## PMIC power-on sequence (ddp_dsi_power_on, transcribed)

Panel/DSI rails are programmed through MT6331 PMIC bitfield setters:
each write is `pmic_lock(); pmic_config_interface(reg, val, mask, shift); pmic_unlock();`
(val is the setter's argument from the power-on body). In order
(reg, mask, shift); first entry's tail block sets shift=6 with the
mask arriving from the preceding block (see disasm VA
0xFFFFFFC000589124):

```
0x84FC (s=6)        0x84FC (m=3,s=8)   0x84FC (m=3,s=10)  0x84FC (m=3,s=12)
0x84FE (m=1,s=8)    0x84FE (m=1,s=9)   0x84FE (m=3,s=12)  0x84FE (m=3,s=14)
0x8500 (m=3,s=0)    0x8500 (m=15,s=2)
0x8502 (m=255,s=0)  0x8502 (m=255,s=8)
0x8504 (m=1,s=0..3) 0x8506 (m=3,s=0,4,8,12)
0x8508 (m=1,s=0) (m=3,s=4)
0x850A (m=127,s=0) (m=1,s=7) (m=127,s=8) (m=1,s=15); read 0x8512 (m=63,s=0)
0x850C (m=63,s=0)   0x850E (m=63,s=0)   0x8510 (m=63,s=0)
0x8514 (m=7,s=11)
0x8516 (m=7,s=0) (m=7,s=4) (m=7,s=8); read 0x8516 (m=7,s=12)
0x8518 (m=255,s=0)
```

Registers 0x84FC–0x8518 are the MT6331 LDO/BUCK control block for the
display rails (AVDD/AVEE bias + DSI/MIPI supplies); exact rail names
need the MT6331 datasheet mapping. `DSI_PHY_clk_setting`
(VA rel. 0x585688) opens with a similar PMIC block at 0x8444–0x8456
(masks/shifts likewise extractable) before the PHY register writes.

## Symbol map (expanded, from decoded kallsyms)

Beyond the table above, the stock kallsyms (fully decoded — see
s6e3ha0-init.md recovery method) gives the DSI driver surface:
`DSI_Reset` (0x57CC78 rel.), `ddp_dsi_reset`, `DSI_SetMode`,
`DSI_SetVdoFrmMode`, `ddp_dsi_is_busy`/`is_idle`, `DSI_Swap_Port`,
`DSI_DisableClk`, `DSI_clk_ULP_mode`, `DSI_clk_HS_state/mode`,
`_dsi_cmd_mode_parse_state`, `DSI_DumpRegisters`,
`DSI_WaitForNotBusy`, `ddp_dsi_stop`, `ddp_dsi_build_cmdq`,
`DSI_WaitVMDone`, `DSI_SleepOut`, `DSI_Wakeup`,
`DSI_BackupRegisters`, `DSI_RestoreRegisters`,
`DSI_BIST_Pattern_Test`, `DSI_PS_Control`, `DSI_TXRX_Control`,
`Panel_Master_DDIC_config` (0x5BFDA4), `ddp_dsi_switch_lcm_mode`.

Open puzzle: the VA range around `DSI_PHY_clk_setting`
(0x585688 rel.) disassembles — under both delta 0 and the
`+0x80000` delta proven at `lcm_init` — into a dense forest of
tiny PMIC bitfield-setter thunks (lock/config/unlock/ret, one per
register bitfield, mostly without kallsyms entries), and the
register writes in `ddp_dsi_config`'s window are likewise mostly
PMIC setters (regs 0x88xx). `DSI_PHY_clk_setting`'s own body is
therefore not at its naive VA→fileoff mapping: this region's
section delta differs (per-section VA/fileoff deltas, as with
__start_rodata), or the body is reached via the setter forest.
Immediate-constant scans find no `0x1401B000`/`0x10215000`
materialization except one coincidental pair, so TX/DSI bases are
loaded from globals/ioremap structures, not immediates.
`ddp_dsi_power_on`'s PMIC sequence above was extracted at the
wrapper level and is delta-independent (called via relative bl).

Update (same day): delta is **per-section** — scoring `bl`-target
symbol hits per candidate delta gives a perfect 133/133 at
delta −0xC4000 for `memset`'s section vs +0x80000 proven at
`lcm_init`. The setter forest spans fileoff `0x57002C–0x58C9DC`
(1,629 thunks, 0x34 bytes each) with real driver code in the
inter-setter gaps; DSI bodies live in those gaps under per-chunk
deltas. Next step: anchor each gap chunk's delta from a symbol
starting inside it (prologue + `bl`-target validation), then
transcribe `DSI_PHY_clk_setting`/`DSI_PHY_TIMCONFIG` from their
gap bodies.

Also recovered: a DISPSYS descriptor array at Image fileoff
`0xDB2000` (nearest symbol `_einittext` under delta +0x80000):
eleven u32 physical bases `0x1401B000, 0x1401C000, 0x1401D000,
0x1401E000, 0x1401F000, 0x14020000, 0x14021000, 0x14022000,
0x14023000, 0x10215000, 0x10216000`, NUL-terminated, followed by
small-int groups ({2,4,9,-1}, {3,5,10,-1}, {1,2,15,-1}, … —
likely IRQ/clock ids per block). This is the table the DSI/TX
ioremap setup walks; code referencing it (via its VA under the
data-section delta) is the entry to the PHY programming.

## Next steps

1. Transcribe `DSI_PHY_clk_setting` register writes to MIPI_TX0
   (0x10215000): PLL divider programming from the HS clock target in
   `lcm_get_params` (see s6e3ha0-init.md fields at +368..).
2. Transcribe `DSI_Config_VDO_Timing` (not needed for command mode
   unless switching) and `ddp_dsi_config` dispatch.
3. Cross-check `Panel_Master_dsi_config_entry` — likely the DSI
   register-init table used at boot.
4. Implementation (separate from this research): a `dsi_hal.S`
   SRGN-style init using the recovered sequence + #39 panel cmds,
   QEMU-testable only via register-write trace (no DSI model in
   QEMU virt) — device verification under #137.
