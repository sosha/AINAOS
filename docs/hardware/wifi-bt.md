# WiFi + Bluetooth (MT6630 combo) — #119, #61, #63

**Status:** partially unblocked. The BSP cust tree + `x2xtreme_defconfig` + `mt6795.dtsi` now pin the combo-chip *selection* (MT6630, SDIO data plane) and the WLAN EINT wiring path directly. The WMT/STP **protocol** and **firmware load** are still closed (MTK ships `wcn`/`stpgps` as prebuilt `.ko`; no in-tree source). The modem shared-memory carve-out (CCCI) is now answered by the DTSI.

All cust paths relative to `reference/lineage-kernel/drivers/misc/mediatek/mach/mt6795/gionee6795_lwt_l1/`.

## Direct evidence

### Combo chip + transport (defconfig — `arch/arm64/configs/x2xtreme_defconfig`)
- `:1374 CONFIG_MTK_COMBO_CHIP_MT6630=y` and `CONFIG_MTK_COMBO_CHIP="MT6630"` → **MT6630** (matches `factory-init.md`). MT6620 explicitly off.
- `:1387 CONFIG_MTK_COMBO_COMM_SDIO=y` → combo **data plane is SDIO** (not UART-only); UART2 still carries STP control.
- `:1116 CONFIG_MTK_WIFI_MCC_SUPPORT=y`, `:1122 CONFIG_MTK_FM_CHIP="MT6630_FM"`, `:1125 CONFIG_SDIOAUTOK_SUPPORT=y`.
- `:1353 CONFIG_MTK_CONN_MD=y` (connection-mode modem); `:938 CONFIG_MD32_SUPPORT=y` (MD32 co-proc).
- WLAN STP control driver is `# CONFIG_MTK_WMT_CCCI is not set` (STP, not CCCI, for the WLAN half).

### No in-tree WLAN/GPS source — closed `.ko` (tree-gap, direct)
- No `wcn*` / `stpgps` / `stpwmt` / `wmt` / `bcmbcm` / `m4118` source anywhere under `reference/lineage-kernel` (full-tree grep). The only hit is a stub: `drivers/misc/mediatek/mach/mt6795/include/mach/mtk_wcn_cmb_stub.h`. → **WMT/STP protocol, 802.11 command iface, and HCI are all in Gionee's closed `wcn`/`stpgps` `.ko` + `6620_launcher` — must be disassembled from stock.**

### WLAN EINT wiring path (cust `core/board.c`)
- `:60-63`:
```c
const static u32 mtk_wcn_cmb_sdio_eint_pin = GPIO_WIFI_EINT_PIN;
const static u32 mtk_wcn_cmb_sdio_eint_num = CUST_EINT_WIFI_NUM;
const static u32 mtk_wcn_cmb_sdio_eint_m_eint = GPIO_WIFI_EINT_PIN_M_EINT;
const static u32 mtk_wcn_cmb_sdio_eint_m_gpio = GPIO_WIFI_EINT_PIN_M_GPIO;
```
- `:137` `mt_eint_unmask(mtk_wcn_cmb_sdio_eint_num)` (WLAN wake enable) / `:156` `mt_eint_mask(...)` (disable).
- The pin/EINT *numbers* (`GPIO_WIFI_EINT_PIN`, `CUST_EINT_WIFI_NUM`) come from DCT `cust_gpio_usage.h`/`cust_eint.h` (undecodable `codegen.dws`) — value not in tree; the stock EINTC table (`input.md`: WIFI/WLAN EINT) is the authoritative source.

### Stock DTB cross-check (2026-12-16) — `rea-work/boot_dtb.dts`
Extracted from `reference/firmware/boot.img` @`0x62517f` (see `audio.md`/`keypad.md` for extraction notes):
- **`WIFI@4` EINT**: `interrupts = <0x04 0x08>` (EINT 4, level-high-ish 0x8), `debounce = <0x04 0x00>` — `boot_dtb.dts:325-329`. Physical GPIO number still DCT-gated (no pinctrl overlay in DTB).
- **`mt3326-gps`**: `mt3326-gps@0xffffffff { compatible = "mediatek,mt3326-gps"; }` (`:841-843`) — GPS is an **internal MT3326 die inside the MT6630 combo package** (no external GPS chip node), confirming the combo handles GPS via WMT/STP.
- Sensor platform nodes (`hwmsensor@0`, `gsensor@0`, `als_ps@0`, `gyroscope@0`, `barometer@0`, `msensor@0`, `orientation@0`, `batchsensor@0` + `m_*_pl` platform drivers, `:1515-1570`) — device-tree stubs only; no bus/addr details (they come from the cust files, see `sensors.md`).

### Modem CCCI + shared-memory carve-out (stock DTB — authoritative)
`rea-work/boot_dtb.dts`:
- `:147-153` `reserved-memory`: `reserve-memory-ccci_md1 { compatible="reserve-memory-ccci_md1"; no-map; size=<0 0x4200000>; /* 66 MB */ alignment=<0 0x2000000>; alloc-ranges=<0 0x40000000 0 0xc0000000>; };` → **stock carve-out is 66 MB, not the BSP DTSI's 82 MB** (`mt6795.dtsi:147-153`) — a real build discrepancy; stock is authoritative for AINAOS.
- `:1471-1481` `MDCLDMA@0x200F0000 { reg=<0x200f0000 0x3000>, <0x200e0000 0x3000>, <0x1020a000 0x1000>; interrupts=<0 0xea 0x4>, <0 0x8c 0x8>, <0 0xe9 0x2>; cldma,major=0xb8; md_smem_size=<0x200000>; }` — corroborates `stock-runtime.md` DMALDMA bases and the 2 MB shared-memory size.
- `:560-569` `AP_CCIF0@0x1020A000` (irq `0 0x8c 0x8` = 140) + `MD_CCIF0@0x1020B000`.

See `ccci.md` for the full updated carve-out table.

## What #119 must still produce (stock-kernel / closed-`.ko` path)

1. WMT/STP power-on sequence over UART2 + SDIO (`6620_launcher -m 4`, `WIFI_RAM_CODE_MT6630` + `WMT.cfg` from `blu-xl/docs/reference/` vendor extracts; closed `wcn`/`stpgps` `.ko` disassembly).
2. 802.11 command interface + Bluetooth HCI layer (closed; Frida/CLI read-only trace on stock).
3. Modem MD32 boot + CCCI handshake (now that the DTSI carve-out is known; runtime `md32_d/p.bin` from `factory-init.md` §4).

## Prior gap inventory (pre-BSP, retained)

- Combo chip MT6630; transport UART2 `/dev/ttyMT2` (`0x11004000`) STP + WMT multiplex; `6620_launcher -m 4`; char nodes `stpwmt c190`/`stpgps c191`/`stpbt c192`/`wmtWifi c153`/`fm c193`; `wmt_loader` oneshot; GPS sysfs + WiFi state dirs — all from `factory-init.md` §1.
