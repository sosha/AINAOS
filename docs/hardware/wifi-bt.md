# WiFi + Bluetooth (MT6630 combo) — research plan (#119, #61, #63)

**Status:** gated — post-demo + needs-hardware. Connectivity architecture is pinned from factory init scripts; the WMT/STP protocol and firmware load are not reverse-engineered yet. This note is a plan + gap inventory, not a REA finding.

## What is already known (no hardware session)

| Fact | Value | Source |
|---|---|---|
| Combo chip | MT6630 (BT/FM/GPS/WiFi) | `factory-init.md` §1 |
| Transport | UART2 `/dev/ttyMT2` (`0x11004000`) carries STP; WMT multiplexes BT/FM/GPS/WiFi | `factory-init.md` §1 |
| Launcher | `6620_launcher -m 4 -p /system/etc/firmware/` (mode 4 = STP/UART+SDIO combo) | `factory-init.md` factory:80-83 |
| Char nodes | `stpwmt` c190, `stpgps` c191, `stpbt` c192, `wmtWifi` c153, `fm` c193 | `factory-init.md` factory:12-22,61-63 |
| Detect service | `wmt_loader` oneshot | `factory-init.md` factory:75-78 |
| GPS sysfs | `/sys/class/gpsdrv/gps/{pwrctl,suspend,state,pwrsave,status}` | `factory-init.md` factory:47-51 |
| WiFi state dirs | `/data/misc/wifi{,/sockets}`, `/data/misc/wpa_supplicant` (0770 wifi:wifi) | `factory-init.md` factory:54-58 |

## What #119 must produce (hardware session, user's #137 track)

1. WMT/STP power-on sequence over UART2 (stock `6620_launcher` + `mtk_wmt_detect.ko` / `mtk_stp_wmt*` disassembly).
2. Firmware load path: `WIFI_RAM_CODE_MT6630` + `WMT.cfg` from `blu-xl/docs/reference/` vendor extracts.
3. SDIO transport for WiFi (host controller + function) if the combo uses SDIO for the WLAN data plane.
4. 802.11 command interface and Bluetooth HCI layer (Frida/CLI trace on stock, read-only).
5. One `docs/hardware/wifi-bt.md` note citing `file:line` evidence, then AINAOS driver stubs behind the capability registry.

## Blocked by

- `needs-hardware`; `priority/post-demo`.
