# Keypad — #119

**Status:** partially unblocked. The cust tree (`gionee6795_lwt_l1/keypad/mtk_kpd.h`) + `include/mach/hal_priv_kpd.h` + `board.c` yield **direct-confidence** facts for the pwr/rst key source, two-key reboot, slide-QWERTY enablement, and the KPD register map. What remains gated: physical row/column pinmux and the numeric debounce value (DCT `cust_gpio_usage.h`/`cust_kpd.h`, undecodable `codegen.dws`).

## Direct evidence

### Keypad controller register map
`include/mach/hal_priv_kpd.h:6-27` (offsets relative to `kp_base`):

| Reg | Off | | Reg | Off |
|---|---|---|---|---|
| `KP_STA` | 0x0000 | | `KP_DEBOUNCE` | 0x0018 |
| `KP_MEM1` | 0x0004 | | `KP_SCAN_TIMING` | 0x001C |
| `KP_MEM2` | 0x0008 | | `KP_SEL` | 0x0020 |
| `KP_MEM3` | 0x000C | | `KP_EN` | 0x0024 |
| `KP_MEM4` | 0x0010 | | | |
| `KP_MEM5` | 0x0014 | | | |

`hal_pub_kpd.h`: `KPD_NUM_MEMS 5`, `KPD_MEM5_BITS 8`, `KPD_NUM_KEYS 72` (4×16 + 8). `KPD_DEBOUNCE_MASK = (1<<14)-1`.

### Controller base — **RESOLVED: stock DTB confirms `0x10010000`** (2026-12-16)
The stock `boot.img` DTB (extracted to `rea-work/boot_dtb.dtb`, decompiled `rea-work/boot_dtb.dts` — see below) has the keypad node:
```
KP@0x10010000 { compatible = "mediatek,KP"; reg = <0x10010000 0x1000>; interrupts = <0x00 0xa2 0x02>; };
```
(`boot_dtb.dts:449-453`). So `docs/archive/PLAN-2026-11-28.md` §2.5's `KEYPAD 0x10010000` is correct for this unit; `mt_reg_base.h`'s `KP_BASE 0xF0010000` is the BSP's virtual/remapped window, not the physical MMIO. AINAOS should use **`0x10010000`**, IRQ 162 (0xa2), trigger 0x02 (edge).

### Key source + reboot (cust `mtk_kpd.h`)
- `:34` `KPD_PWRKEY_MAP KEY_POWER`
- `:35` `KPD_PWRKEY_USE_EINT KPD_NO` (power key **not** via EINT)
- `:36` `KPD_PWRKEY_USE_PMIC KPD_YES` (power key via **PMIC**)
- `:37` `KPD_DRV_CTRL_BACKLIGHT KPD_NO` — backlight **retired to the Lights framework**
- `:38` `KPD_BACKLIGHT_TIME 8` (s)
- `:45` `KPD_HAS_SLIDE_QWERTY KPD_NO` (slide/QWERTY disabled; the `hwPowerOn/Down(LDO_VCAM_IO)` paths `:47-54` are dead)
- `:85-89` two-key reboot: `TWOKEY_REBOOT_NORMAL_MODE` + `TWOKEY_REBOOT_OTHER_MODE` (one-key variants commented out); `KPD_PMIC_RSTKEY_MAP KEY_VOLUMEUP` → **RSTKEY mapped to VOL_UP**; `:90` `KPD_PMIC_LPRST_TD 1` (long-press-reset timeout = **11 s**; table `0:7s 1:11s 2:14s 3:5s`)
- Backlight wake keys `:40-42`: `KEY_ENDCALL, KEY_POWER, …`

Handlers `hal_pub_kpd.h`: `kpd_pmic_pwrkey_hal`, `kpd_pmic_rstkey_hal`, `kpd_pwrkey_handler_hal`, `kpd_init_keymap`, `kpd_get_keymap_state`.

### Debounce
`core/board.c:181,192-193`:
```c
u32 ints[2] = {0,0};
of_property_read_u32_array(node, "debounce", ints, ARRAY_SIZE(ints));
mt_gpio_set_debounce(ints[0], ints[1]);
```
EINT debounce is read from a device-tree `debounce` property — the value lives in `cust_eint.dtsi` (DCT-generated; not in tree), so the numeric timing is still unknown.

### Backlight (cust)
`leds/mt65xx/cust_leds_def.h`: `IWLED_SUPPORT` on; `enum mt65xx_led_mode` = `NONE/PWM/GPIO/PMIC/CUST_LCM/CUST_BLS_PWM`; `enum mt65xx_led_pmic` = `LCD_ISINK, NLED_ISINK0..3`. This is the MTK LED framework — a separate concern from the KPD backlight retirement above.

## What is still hardware-gated

1. **Row/column pinmux** — physical KPD row/col GPIOs and reset pin are in DCT `cust_gpio_usage.h`/`cust_kpd.h` (undecodable `codegen.dws`) or live `/sys/kernel/debug/gpio` + pinctrl. **Note:** the stock DTB has no pinctrl/GPIO-number overlay for KP either (only `KP@0x10010000` with reg+IRQ — `boot_dtb.dts:449`), so pinmux truly lives in the DCT-generated headers or live debugfs.
2. **Numeric debounce** — DT `debounce` property value (`board.c:192`), from `cust_eint.dtsi`. The stock DTB's EINTC node shows debounce per-EINT (e.g. ACCDET `0x3e800`) but has no KP EINT entry (power key is PMIC-sourced per `mtk_kpd.h:36`).
3. **Keymap table** — the actual `cust_kpd.h` keymap array; `hal_pub_kpd.h` exposes the init API but the table is generated.

## Stock DTB cross-check (2026-12-16) — `rea-work/boot_dtb.dts`

Extracted from `reference/firmware/boot.img` offset `0x62517f` (27 929 bytes, FDT v17; scripts `rea-work/scan_gz.py` + `fdt_probe.py` + `dtb_extract.py`). Key nodes relevant to keypad:

- `KP@0x10010000` (above) — confirms base + IRQ 162.
- EINTC `@0x1000B000`, `max_eint_num 0xc0` (192), `deint_possible_irq <0xbd 0xbe 0xbf 0xc0>` (189-192) — matches `input.md` EINTC table.
- No KP pinctrl/pinmux node in the DTB — the DCT gap stands.

## Prior gap inventory (pre-BSP, retained)

- `cust_kpd.h` absent from extracted sources; KP row / RST pin numbers + debounce timing all missing — `docs/archive/PLAN-2026-11-28.md` blocked list.
