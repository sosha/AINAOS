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

### Modem CCCI + shared-memory carve-out (DTSI — answers a ccci.md gap)
`arch/arm64/boot/dts/mt6795.dtsi`:
- `:143-153` `reserved-memory`: `reserve-memory-ccci_md1 { compatible="reserve-memory-ccci_md1"; no-map; size=<0 0x5200000>; /* md_size+smem_size */ alignment=<0 0x2000000>; alloc-ranges=<0 0x40000000 0 0xC0000000>; };` → **the modem/CCCI reserved-memory region is `0x40000000`..(+`0xC0000000` span), size `0x5200000` (≈82 MB), 32 MiB-aligned** — this is the answer to the "unknown carve-out address" in `ccci.md` §1 (the DTS node, not `/proc/iomem`).
- `:1457-1470` `MDCLDMA@0x200F0000 { reg=<0x200F0000 0x3000(AP CLDMA)>, <0x200E0000 0x3000(MD CLDMA)>, <0x1020A000 0x1000(AP CCIF)>; interrupts=<0 234 0x4>, <0 140 0x8>, <0 233 0x2(MD1 WDT)>; cldma major=184; md_smem_size=<0x200000>; }` → corroborates `stock-runtime.md` DMALDMA bases **and** the `md_smem_size 0x200000` (2 MB) already noted in `ccci.md`.
- `:481-490` `AP_CCIF0@0x1020A000` (irq `0 140 0x8`) + `MD_CCIF0@0x1020B000`.

## What #119 must still produce (stock-kernel / closed-`.ko` path)

1. WMT/STP power-on sequence over UART2 + SDIO (`6620_launcher -m 4`, `WIFI_RAM_CODE_MT6630` + `WMT.cfg` from `blu-xl/docs/reference/` vendor extracts; closed `wcn`/`stpgps` `.ko` disassembly).
2. 802.11 command interface + Bluetooth HCI layer (closed; Frida/CLI read-only trace on stock).
3. Modem MD32 boot + CCCI handshake (now that the DTSI carve-out is known; runtime `md32_d/p.bin` from `factory-init.md` §4).

## Prior gap inventory (pre-BSP, retained)

- Combo chip MT6630; transport UART2 `/dev/ttyMT2` (`0x11004000`) STP + WMT multiplex; `6620_launcher -m 4`; char nodes `stpwmt c190`/`stpgps c191`/`stpbt c192`/`wmtWifi c153`/`fm c193`; `wmt_loader` oneshot; GPS sysfs + WiFi state dirs — all from `factory-init.md` §1.
