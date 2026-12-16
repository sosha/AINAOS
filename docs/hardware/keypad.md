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

### Controller base — **discrepancy to reconcile**
`include/mach/mt_reg_base.h:59` defines `#define KP_BASE (0xF0010000)` — this is the **MISC-region** address the BSP register-offset macros use. `PLAN.md` §2.5 lists `KEYPAD 0x10010000` (the **AROMM** region). These are two different windows into the same block; the stock iotree/`/proc/iomem` value must be checked to confirm which base the stock driver actually maps. **Flag: verify against stock DTB/iomem before writing the AINAOS MMIO constant.**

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

1. **Row/column pinmux** — physical KPD row/col GPIOs and reset pin are in DCT `cust_gpio_usage.h`/`cust_kpd.h` (undecodable `codegen.dws`) or live `/sys/kernel/debug/gpio` + pinctrl.
2. **Numeric debounce** — DT `debounce` property value (`board.c:192`), from `cust_eint.dtsi`.
3. **Keymap table** — the actual `cust_kpd.h` keymap array; `hal_pub_kpd.h` exposes the init API but the table is generated.
4. **KP base confirmation** — `0xF0010000` (MISC, source) vs `0x10010000` (AROMM, `PLAN`): verify which the stock maps.

## Prior gap inventory (pre-BSP, retained)

- `cust_kpd.h` absent from extracted sources; KP row / RST pin numbers + debounce timing all missing — `PLAN.md` blocked list.
