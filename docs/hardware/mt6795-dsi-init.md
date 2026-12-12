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

## PHY clock setting (from generic MTK source, same driver family)

`DSI_PHY_clk_setting`/`DSI_PHY_TIMCONFIG` transcribed from
`drivers/misc/mediatek/dispsys/mt6795/ddp_dsi.c` in
`STUFF/MTK SOURCE CODE/MT6795.kernel-master.zip` (function names and
structure match the stock binary symbols exactly; register offsets
from `ddp_reg.h` in the same tree). TX register block (base
`0x10215000` for DSI0): CON `0x00`, CLOCK_LANE `0x04`, DATA_LANE0–3
`0x08/0x0C/0x10/0x14`, TOP_CON `0x40`, BG_CON `0x44`, PLL_CON0
`0x50`, PLL_CON1 `0x54`, PLL_CON2 `0x58`, PLL_CON3 `0x5C`, PLL_CHG
`0x60`, PLL_TOP `0x64`, PLL_PWR `0x68`, PHY_SEL `0x7C`.

Sequence per DSI module (lane_swap_en=0 path, our panel):

1. BG_CON: `RG_DSI_BG_CORE_EN=1`, `RG_DSI_BG_CKEN=1`; mdelay(1)
2. TOP_CON: `RG_DSI_LNT_HS_BIAS_EN=1`
3. CON: `RG_DSI_CKG_LDOOUT_EN=1`, `RG_DSI_LDOCORE_EN=1`
4. PLL_PWR: `DA_DSI_MPPLL_SDM_PWR_ON=1`
5. PLL_PWR: `DA_DSI_MPPLL_SDM_ISO_EN=0`; mdelay(1)
6. PLL_CON0: TXDIV0/TXDIV1/PREDIV=0 from data-rate table
   (`data_Rate = PLL_CLOCK*2`; ≥500→txdiv=1, ≥250→2, ≥125→4,
   >62→8, ≥50→16); PLL_CON2 PCW fields from
   `pcw = data_Rate*txdiv/13` (H = pcw&0x7F, frac bytes by
   repeated ×256 mod 13); if SSC enabled: PLL_CON1
   `SSC_PH_INIT=1`, `SSC_PRD=0x1B1`, PLL_CON3
   `SSC_DELTA=SSC_DELTA1=(delta1*data_Rate*txdiv*262144+281664)/563329`
   (delta1 = ssc_range or 5)
7. PLL_CON1: `SDM_FRA_EN=1`
8. CLOCK_LANE: `RG_DSI_LNTC_LDOOUT_EN=1`; DATA_LANE0–3:
   `RG_DSI_LNTn_LDOOUT_EN=1` per lane (LANE_NUM=4)
9. PLL_CON0: `RG_DSI0_MPPLL_PLL_EN=1`; mdelay(1)
10. PLL_CHG: `SDM_PCW_CHG` 0→1 pulse; PLL_CON1 `SSC_EN` per params
11. TOP_CON: `RG_DSI_PAD_TIE_LOW_EN=0`; mdelay(1)

For this panel (`lcm_get_params` fields: type=2 at +0, width@+16,
height@+20, 4 at +368 (lanes in the DSI sub-struct), 390 at +532 —
inferred PLL_CLOCK, see s6e3ha0-init.md caveat): data_rate=780,
txdiv=1, pcw=60 (frac bytes 0), so PLL_CON2 = `0x3C000000` and
SSC_DELTA = 1815 (`0x07170717` packed) with delta1=5.

## PHY timing (DSI_PHY_TIMCONFIG)

Computes from `ui = 1000/(PLL_CLOCK*2)+1` and
`cycle_time = 8000/(PLL_CLOCK*2)+1` (or the pll_div path when
PLL_CLOCK=0), then:

- `HS_TRAIL = max(1, (4+60)/cycle) + 10`
- `HS_PRPR = (0x40 + 5*ui)/cycle` (min 1)
- `HS_ZERO = (0xC8 + 10*ui)/cycle`, minus HS_PRPR if larger
- `LPX = 0x50/cycle` (min 1); `TA_GET = 5*LPX`,
  `TA_SURE = 3*LPX/2`, `TA_GO = 4*LPX`
- `DA_HS_EXIT = (0x3C + 0x80*ui)/cycle`
- `CLK_TRAIL = 0x64/cycle + 10` (min 2), `CLK_ZERO = 0x190/cycle`
- `CLK_HS_PRPR = 0x40/cycle` (min 1), `CLK_HS_EXIT = 2*LPX`,
  `CLK_HS_POST = (0x3C + 0x80*ui)/cycle`

Packed into DSI0 regs TIMECON0–3 at `0x1401B000+0x110/0x114/0x118/0x11C`
(byte order `[LPX, HS_PRPR, HS_ZERO, HS_TRAIL]`,
`[TA_GO, TA_SURE, TA_GET, DA_HS_EXIT]`,
`[CONT_DET, 0, CLK_ZERO, CLK_TRAIL]`,
`[CLK_HS_PRPR, CLK_HS_POST, CLK_HS_EXIT, 0]`).
For PLL_CLOCK=390 (ui=2, cycle=11): HS_TRAIL=15, HS_PRPR=6,
HS_ZERO=14, LPX=7, TA_GET=35, TA_SURE=10, TA_GO=28,
DA_HS_EXIT=28, CLK_TRAIL=19, CLK_ZERO=36, CLK_HS_PRPR=5,
CLK_HS_EXIT=14, CLK_HS_POST=28 →
TIMECON0=`0x0F0E0607`, TIMECON1=`0x1C230A1C`, TIMECON2=`0x13240000`
(CONT_DET=0 assumed), TIMECON3=`0x000E1C05`.
(Early-porting fixed constants in the same source:
`0x0B010102 / 0x120A0308 / 0x0A020000 / 0x00041201 / TIMECON4 0x00023000`.)

## Live register ground truth (2026-12-12, stock Android debugfs dump)

Captured via `/sys/kernel/debug/disp/dump` +
`/sys/kernel/debug/musb-hdrc/regdump` over adb-root (`/dev/mem` is
blocked even for RAM on this kernel — STRICT_DEVMEM). Full dumps in
`docs/hardware/stock-runtime/disp-dump-20261212.txt` and
`musb-*-20261212.txt`.

- **MIPITX Clock: 390** — PLL_CLOCK=390 confirmed by live hardware
  (the `get_params` +532 field inference was correct).
- DSI0: CMD_MODE, FSM idle, LINE Counter 2560.
  `COM_CTRL(+0x10)=0x12`, `MODE_CTRL(+0x14)=0` (CMD),
  `TXRX_CTRL(+0x18)=0x0001023C`, `PSCTRL(+0x1C)=0x00030870`,
  `MEM_CONTI(+0x90)=0x3C`, `PHY_PCPAT(+0x100)=0x55`,
  `PHY_LCCON(+0x104)=0x01`.
- **TIMECON0 (+0x110) = `0x090E0607`** — LPX=7 ✓, HS_PRPR=6 ✓,
  HS_ZERO=14 ✓ (formulas exact), but **HS_TRAIL=9** (formula gave
  15 — panel params override HS_TRAIL).
- **TIMECON1 (+0x114) = `0x1C230A1C`** — bit-exact vs formula
  (TA_GO=28, TA_SURE=10, TA_GET=35, DA_HS_EXIT=28) ✓✓
- **TIMECON2 (+0x118) = `0x0B240000`** — CLK_ZERO=36 ✓ formula;
  **CLK_TRAIL=11** (formula gave 19 — panel override); CONT_DET=0.
- **TIMECON3 (+0x11C) = `0x000E1C05`** — bit-exact vs formula ✓✓
- TIMECON4 (+0x120) = `0x00022E09` (early-porting constant in
  generic source was `0x00023000` — stock differs).
- MUSB idle state: `FAddr=0x20` (as dumped), `Power=0x00`,
  `DevCtl=0x00`, `Index=0x01` — peripheral not enumerated at dump
  time (adb runs over the same USB0 gadget; dump taken between
  transfers). No MIPITX register section exists in `disp/dump`
  (PLL_CON* values remain source-derived: CON2=`0x3C000000`).

## Next steps

1. ~~Transcribe `DSI_PHY_clk_setting`~~ — done above from generic
   MTK source (`ddp_dsi.c` in MT6795.kernel-master.zip), including
   computed PLL/timing values for this panel.
2. Transcribe `DSI_Config_VDO_Timing` (not needed for command mode
   unless switching) and `ddp_dsi_config` dispatch.
3. Cross-check `Panel_Master_dsi_config_entry` — likely the DSI
   register-init table used at boot.
4. Implementation (separate from this research): a `dsi_hal.S`
   SRGN-style init using the recovered sequence + #39 panel cmds,
   QEMU-testable only via register-write trace (no DSI model in
   QEMU virt) — device verification under #137.
