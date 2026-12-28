# MT6795 Hardware Bring-Up Investigation — 2026-12-28

Session target: BLU Pure XL (`MT6795`, 3 GB DDR, Samsung S6E3HA0 WQHD 1440×2560 dual-DSI AMOLED) running `beta` (`b348379` + diagnostic commits on `fix/mt6795-fb-diag`).
`gemma-3-270m-it-Q4_K_M.gguf` (241.4 MiB) was staged on `/cache/models/` (`mmcblk0p16`).
Stock Android `boot.img` (`cf2b71c1...`) was restored to `mmcblk0p7` and readback-verified at the end of the session.

## Summary Table

| Issue | Status | Evidence |
|---|---|---|
| Boot freeze on `msr daifclr, #2` (dead shell, keypad, touch) | **Root-caused** (2 stacked bugs) | `expdb` stopped at `B_SMP=0x2`, `B_HPIR=0x9a` (INTID 154 = USB MU3D SPI 122), `B_ISP3=0xffff7f00` |
| `kernel/irq/irq.S` skips USB0/MU3D/MSDC0 handlers | **Fixed** on `fix/mt6795-fb-diag` | UART check used `b.ne 1f` straight to `gic_eoi` |
| USB MU3D INTID 154 level-triggered IRQ storm | **Proven via mask** (needs `U3D_LV1IECR` top-half mask or polling) | Masking bit 26 of `GICD_ICENABLER4` (`0x10221190`) unblocked `B_YLD` → `SH_ENT` → `SH_KPD` → `VGP1` → `PROBE final=0x0` → `PKBLANK=0x0` |
| 180° panel mount (`OVL0_L0_CON` / `OVL0_L0_ADDR`) | **Confirmed intentional** (reverted experiment) | Clearing bits `10:8` and setting `0xF1FC0000` only rotated the image upside down |
| Hot magenta tiles + per-boot horizontal wrap | **Open** (OVL0 ruled out) | Persisted identically with `OVL0_L0_CON=0x10020ff` and `0x10027ff`; suspect `DSI0`/`DSI1` CMD_MODE / `UFOE` sync in `fb_hw_trigger` |
| No `TPD1` tap events after `PROBE final=0x0` | **Open** | `expdb` ended at `PKBLANK=0x0` (inside `pwm_init`); need post-`notes_load` / `fb_ui_render` / `touch_poll` checkpoints |
| Leaked `fb_stripe_early` diagnostic stripes | **Removed** on `fix/mt6795-fb-diag` | Cleaned from `platform/mt6795/platform_init.S` |

---

## 1. Boot Freeze & Dead Touch: `kernel/irq/irq.S` + USB MU3D INTID 154

### Evidence (`expdb` from `mmcblk0p12`, AXL1 ring at +8 MiB)

Before masking INTID 154 (`boot-bchk.img`, `boot-gicchk.img`, `boot-irqfix.img`):

```text
AINAOS boot: platform_init done
AINAOS boot: scheduler initialised
AINAOS boot: shell bring-up (pre uart_rx_init)
AINAOS boot: uart_rx_init done
AINAOS boot: shell task created
FB_BASE=0xf1fc0000
FB_SRC=0x2
FB_STR=0x1680
FB_W=0x5a0
OVL_EN=0x1
OVL_SZ=0xa0005a0
OVL_PT=0x1680
OVL_CN=0x10027ff
OVL_AD=0xf2dcffff
B_SUP=0x1
B_SMP=0x2
B_HPIR=0x9a        // INTID 154 = SPI 122 = MT6795 SSUSB/MU3D
B_ISP0=0x0
B_ISP3=0xffff7f00  // 23 stale SPIs pending in 96..127 (incl. SPI 122 / bit 26)
```

`B_YLD=0x3` (immediately after `msr daifclr, #2` in `boot/start.S`) **never fired**, proving CPU0 froze on the first unmasked IRQ before `shell_entry`, `kpd_init`, or `touch_probe` could run.

### Root Cause A: `kernel/irq/irq.S` Dispatch Fallthrough

In `kernel/irq/irq.S`, the UART RX check branched directly to `1f` (`irq_eoi_common` / `gic_eoi`) on both `cbz x9` and `b.ne`, completely skipping:
- `usb_irq_handler` (USB0 / SPI 73)
- `usb_mu3d_irq_handler` (MU3D / SPI 122 / INTID 154)
- `mmc_irq_handler` (MSDC0 / SPI 79 / INTID 111)

Fixed on `fix/mt6795-fb-diag` by chaining `irq_check_usb0` → `irq_usb_mu3d` → `irq_check_msdc`, each jumping to `irq_eoi_common` after servicing.

### Root Cause B: MU3D Top-Half Does Not Clear Level-Triggered Source

Even with `irq.S` fixed (`boot-irqfix.img`), CPU0 still hung on `msr daifclr, #2` with `B_HPIR=0x9a`.
In `hal/usb_mu3d_gadget.S`:
- `usb_mu3d_gadget_init` enables `U3D_EPIER = 0x0004000B` (EP0 | TX1 | TX3 | RX2), `U3D_COMMON_EN = USB2_RESET_CONN_DIS`, and `U3D_LV1IESR = U3D_BMU_INTR | U3D_MAC2_INTR`, then calls `gic_route(154, 0x40)`.
- `usb_mu3d_irq_handler` only writes `U3D_EPISR` and `U3D_COMMON_INTR`; it does **not** clear `EP0CSR` / endpoint CSRs or mask `U3D_LV1IECR` (`0x1127100C`), deferring endpoint servicing to `usb_mu3d_cdc_service` in thread context.
- When `U3D_BMU_INTR` / `U3D_MAC2_INTR` stays asserted as a level source, CPU0 re-enters INTID 154 forever and never reaches thread context.

### Proof (`boot-m154.img`)

Masking INTID 154 in `GICD_ICENABLER4` (`0x10221190`, bit 26) right before `msr daifclr, #2` **immediately unblocked the full boot and touch probe**:

```text
B_YLD=0x3
SH_ENT=0x1
SH_KPD=0x2
VGP1 VOSEL=0x64
VGP1 ENSTAT1=0x701e
TSCAN a=0x20  rc=0x0
CHG6b rc=0x0
PDT=0x344100130036
PDT=0x1010614353e
PDT=0x1201081b005b
PDTN=0x3
F01CFG=0x80
F12NF=0xa
F12OFF=0x20400
PROBE final=0x0
SH_TP=0x400b2bfb
PKRD=0x5
PKWR=0x0
PWMDUTY=0x0
PKBLANK=0x0
```

### Recommended Fix

In `hal/usb_mu3d_gadget.S`:
1. In `usb_mu3d_irq_handler`, mask the asserted bits in `U3D_LV1IECR` (`0x1127100C`) before returning, latch the pending state, and re-enable via `U3D_LV1IESR` only after `usb_mu3d_cdc_service` finishes draining EP0/common status.
2. Alternatively (simplest for bring-up), keep INTID 154 masked and drive `usb_mu3d_cdc_service` purely by cooperative polling in the idle/runtime loop.
3. Also avoid calling `gic_route` on stale pending SPIs left by LK without clearing `GICD_ICPENDR` / controller status first.

---

## 2. Display: Hot Magenta Tiles + Per-Boot Horizontal Wrap

### Observed Symptoms

- All `āinaUI` blue tiles (`0xFFDCA000`, bytes `[0x00, 0xA0, 0xDC, 0xFF]`) render **hot magenta** (exact match for a 1-byte shift: `R=0xFF, G=0x00, B=0xA0`).
- White text (`0xFFFFFFFF`) stays white; black canvas (`0xFF000000`) stays black (alpha byte becomes `0x00` over black background).
- The entire 1440×2560 frame is wrapped horizontally by a **different offset on each boot** (e.g. `Home | Apps | People` shifted right with `Settings` wrapping onto the left edge).
- Bottom tile correctly reads **`Stoundi`** (confirming the flashed `beta` image is running).

### Experiment (`boot-ovlfix.img`) — Ruled Out `OVL0_L0_CON` / `OVL0_L0_ADDR`

LK hands over:
- `OVL_EN=0x1`, `OVL_SZ=0xa0005a0` (1440×2560), `OVL_PT=0x1680` (5760 B)
- `OVL_CN=0x10027ff` (`AEN` bit 8 | `V_FLIP` bit 9 | `H_FLIP` bit 10)
- `OVL_AD=0xf2dcffff` (`= 0xF1FC0000 + 1440*2560*4 - 1`)

Clearing `OVL0_L0_CON` bits `10:8` (`0x10020ff`) and writing `OVL0_L0_ADDR = 0xF1FC0000` (confirmed in `expdb`: `OVL_CN=0x10020ff`, `OVL_AD=0xf1fc0000`) **only flipped the panel 180° upside down**. Color (magenta) and horizontal wrap were unchanged.
- **Conclusion:** The physical panel is mounted 180° rotated; LK's `H_FLIP | V_FLIP` and `0xF2DCFFFF` are intentional and were restored.

### Next Suspects for Hardware Session

1. `platform/mt6795/fb_lk_reuse.S::fb_hw_trigger` writes `DSI_CMDQ[0] = 0x002c3909` (`DCS RAMWR`) and toggles `DSI_START = 0; DSI_START = 1` without resetting column/page window (`0x2A`/`0x2B`) or verifying `DSI0`/`DSI1` dual-port idle / `UFOE` sync (see `docs/evidence/stock-runtime/disp-dump-20261212.txt`: `DSI_DUAL_EN=1`, `MODE=CMD_MODE`, `DSI_CMD+0000=0x002c3909`, `DSI_CMD+0004=0x0900002b`).
2. Test skipping `fb_hw_trigger` (or issuing `0x2A` + `0x2B` + `0x2C` when both `DSI0` and `DSI1` are idle) and dump `DSI0` (`0x1401B000`) / `DSI1` (`0x1401C000`) / `UFOE` (`0x1401A000`) registers into `expdb`.

---

## 3. Touch Probe Succeeded, No `TPD1` Events Yet

On `boot-m154.img`, `touch_probe` completed cleanly (`PROBE final=0x0`, `F12NF=0xa`, `F12OFF=0x20400`) and `pwm_init` completed (`PKBLANK=0x0`). No `TPD1=` / `TPD0=` records appeared afterward.

### Code Path Immediately After `PKBLANK=0x0` (`kernel/shell/shell.S`)

1. `bl notes_load` (line 254)
2. `pwm_set_level` (if `g_settings_bright < 8`)
3. `bl fb_ui_render` (line 265)
4. `shell_prompt` → `shell_readline` → `rl_loop`: `kpd_poll` → `win_poll` → `touch_poll` → `win_touch_route` → `ui_tap`

### Next Checkpoints to Add

- Log `SH_NL=`, `SH_UI=`, and `SH_RL=` around `notes_load`, `fb_ui_render`, and entry to `rl_loop`.
- Log the first non-zero `g_touch_poll_rc` returned by `touch_poll` so I2C2 read failures are immediately visible in `expdb`.
