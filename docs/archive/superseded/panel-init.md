# Samsung S6E3HA0 Init Sequence Extraction & Panel Specification (#39)

> **Superseded:** the recovered init sequence and register map now live in
> `docs/hardware/s6e3ha0-init.md` (from the stock kernel binary) and
> `docs/hardware/mt6795-dsi-init.md` (DSI/PHY). This early stub is kept
> only for provenance; note it mislabels the TX0 base as DSI0.

This document extracts panel specifications and initialization details for the Samsung S6E3HA0 WQHD display on the BLU Pure XL / MediaTek MT6795 from the LK reference material and stock runtime evidence.

---

## 1. Panel Identification

- **Panel Name:** `gn_smd_s6e3ha0_wqhd`
- **Manufacturer & Model:** Samsung S6E3HA0 AMOLED
- **Resolution:** 1440 × 2560 pixels (WQHD)
- **Interface:** MIPI DSI
- **Operation Mode:** **DSI Command Mode** (`cmd_mode`)
- **Kernel Boot Argument:** LK and the stock bootloader populate `lcm=1-gn_smd_s6e3ha0_wqhd` in the kernel command line.

---

## 2. LK and DSI Driver Architecture

- **DSI Controllers:** MT6795 provides dual DSI controllers (`DSI0` at `0x10215000` / `DSI1`). S6E3HA0 runs on DSI0 in command mode.
- **DDP (Display Data Path):** OVL0/OVL1 -> RDMA0/RDMA1 -> Color0/Color1 -> AAL -> Gamma -> UFOE -> Split0 -> DSI0.
- **Command Queue (`cmdq`):** DCS (Display Command Set) commands are sent through the MTK DSI command queue using Type-0, Type-1, Type-2, and Type-3 packets with BTA (Bus Turnaround) for readback support (`DSI_dcs_read_lcm_reg_v2`).

---

## 3. Initialization Sequence Summary

1. **Power & Reset Sequencing:**
   - VSP / VSN power rails enabled via PMIC (MT6397 / MT6331 regulators).
   - HW Reset pin pulsed low then high via GPIO / DISP_REG.
2. **DSI Link Setup:**
   - DSI PLL configuration (26 MHz crystal reference up to multi-GHz DSI clock lanes).
   - LP (Low Power) mode transition for initial DCS command transmission.
3. **DCS Command Tranches (S6E3HA0 Standard):**
   - Software Reset (`0x01`).
   - Sleep Out (`0x11`).
   - Display ON (`0x29`).
   - Custom manufacturer initialization registers (Gamma curve tuning, brightness control, tearing effect line configuration via DCS pages).

---

## 4. Status & Unblocked Work
- With `gn_smd_s6e3ha0_wqhd` confirmed as the sole target panel (replacing older incorrect assumptions of `r63417` or `nt35590`), subsequent display driver implementations (#40, #41, #43) target DSI command mode init sequences directly without guesswork.

## 5. Panel power rails (kernel reference, 2026-12-13)

From the LineageOS kernel tree (`lineage-kernel.md` §4) — the *R63419*
sibling panel's power sequence, recorded as DSI/power background; the
S6E3HA0 above remains the PureXL target:

- Panel rail is MT6331 **LDO VGP1**: enable via `DIGLDO_CON6 (0x0554)`
  bit10, voltage via `DIGLDO_CON19 (0x056E)` VOSEL bits[6:4]
  (5 = 2.8 V = `VOL_DEFAULT`); `hwPowerOn` is refcounted with no
  built-in delay, and the `STBTD` stabilization field (CON6 bits[9:8])
  is never programmed in-tree (preloader default).
- LCD bias is a separate **TPS65132** I2C chip at `0x3E`: EN GPIO high,
  5 ms, then `reg 0x00 = 0x0E`, `reg 0x01 = 0x0E`; suspend pulls EN low.
  Panel reset after bias: RST 1 → 1 ms → 0 → 10 ms → 1 → 10 ms, then the
  init table. (EN GPIO number is DCT-generated — not in the kernel tree.)

