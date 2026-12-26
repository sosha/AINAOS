# MT6795 USB — Cable-Facing Device Path

## Purpose

This document covers the cable-facing USB device path on the BLU Pure XL
(MediaTek MT6795) for CDC-ACM serial and fastboot-loop iteration (#106). It is
the single active USB document; it merges the earlier `usb-scoping.md` and
`mt6795-mu3d-sources.md` notes.

## Hardware blocks & register map (verified from stock DTB)

MT6795 includes two distinct USB controller architectures in its memory map:

| Block | Base Address | Size | Description | Target Use in AINAOS |
|---|---|---|---|---|
| **USB0 (MUSB)** | `0x11200000` | `0x10000` | Separate Mentor Graphics USB2 MUSB HDRC block; GIC SPI 73 in the DTS | Existing AINAOS MUSB implementation; **not** the active TWRP UDC |
| **USB3 / SSUSB (MU3D)** | `0x11270000` | `0x10000` | MediaTek SSUSB device/host controller; TWRP binds `musb-mtu3d` with a `musb-hdrc` UDC child | **Cable-facing device path to implement for CDC-ACM** |
| **USB3_SIF / SIF2** | `0x11280000` / `0x11290000` | `0x10000` each | SSUSB system-interface and PHY windows | MU3D clock, power, reset, and PHY sequence |

## Register map extracted from vendor headers

The resource bases in `mu3d_hal_hw.h` are MAC `0x11270000`, SIF `0x11280000`
and project PHY SIF2 `0x11290000`. The device register window is MAC + `0x1000`
(`0x11271000`); EP control is MAC + `0x1800` (`0x11271800`); USB2 common
registers are MAC + `0x3400` (`0x11273400`). **Do not apply standard MUSB
register offsets at these addresses** — MU3D uses U3D MAC registers and
endpoint/FIFO programming.

Within the device window:

| Register | Offset | Notes |
|---|---|---|
| `LV1ISR/LV1IER` | `+0x00/+0x04` | USB2 common interrupt status/enable |
| `EPISR/EPIER` | `+0x80/+0x84` | Endpoint interrupt status/enable |
| `EP0CSR` | `+0x100` | Endpoint 0 control/status |
| `RXCOUNT0` | `+0x108` | EP0 RX byte count |
| TX endpoint n CSR0/1/2 | `+0x110 + (n-1)*0x10` | |
| RX endpoint n CSR0/1/2/3 | `+0x210 + (n-1)*0x10` | |
| FIFO n | `+0x300 + n*0x10` | EP0 has its own FIFO0 |

USB2 common interrupts are at `+0x1c/+0x18` in the USB2 window; reset/connect/
disconnect are bits 2/4/5. `POWER_MANAGEMENT` is USB2 `+0x04`; soft-connect and
HS-enable are bits 6 and 5.

EP0 uses 32-bit CSR fields: `SETUPPKTRDY` bit 17, `RXPKTRDY` bit 16,
`TXPKTRDY` bit 18, `DATAEND` bit 19, `SENTSTALL` bit 22, `SENDSTALL` bit 25,
and `AUTOCLEAR` bit 30. `EPISR/EPIER` use bit 0 for EP0, bits `[15:1]` for TX
EP1–15, bit 16 for SETUPEND, bits `[31:17]` for RX EP1–15.

Vendor PIO reads use 32-bit FIFO words (unpack up to four bytes); writes use
32-bit words with byte/halfword tail accesses.

## Interrupts

- Standalone USB0 MUSB uses GIC SPI **73** in the DTS.
- SSUSB `USB3@0x11270000` names its MU3D/MUSB interrupt as GIC SPI **122**.
  TWRP reports Linux IRQ **154** for `musb-hdrc`; Linux maps GIC SPI 122 to IRQ
  154 (SPI + 32). This is the interrupt for the live cable-facing UDC.
- In TWRP, `/sys/class/udc/musb-hdrc` resolves under
  `/sys/devices/bus.2/11270000.USB3/musb-hdrc`. Parent driver: `musb-mtu3d`;
  child UDC driver: `musb-hdrc`; parent DT node reports
  `compatible = mediatek,USB3`.

## Phased implementation plan (#58)

### Phase 1 — MU3D clock, power, reset, PHY baseline

Model the active `0x11270000` SSUSB/MU3D path, including its SIF windows at
`0x11280000` and `0x11290000`; keep the separate USB0 MUSB driver distinct.
Use the vendor MU3D init sequence and exact clock/regulator dependencies. Do not
retarget standard MUSB offsets to the SSUSB base: MU3D uses U3D MAC registers
and endpoint/FIFO programming. Resolve SSUSB top-clock, PERI USB0, PHY
reference, and regulator setup from the vendor `musb-mtu3d` path.

### Phase 2 — MU3D Endpoint 0 Enumeration (Control Transfers)

Implement U3D device reset, USB2 common events, and EP0 setup/data/status
handling using the MU3D register map. Serve standard USB requests
(`GET_DESCRIPTOR`, `SET_ADDRESS`, `SET_CONFIGURATION`) from the existing
descriptor table.

### Phase 3 — CDC-ACM Class Driver (Virtual COM Port)

Implement Communications Device Class (CDC) Abstract Control Model (ACM)
descriptors: Communication Interface (Control Endpoint + Interrupt IN), Data
Interface (Bulk IN + Bulk OUT endpoints). Respond to line coding requests
(`SET_LINE_CODING`, `GET_LINE_CODING`).

### Phase 4 — `usb shell` Integration

Hook Bulk OUT/IN buffers to the AINAOS shell ring buffer, exposing `usb shell`
alongside the UART console.

## Current implementation status

### Done (host-validated against fake registers, QEMU only)

- `hal/usb_descriptors.S` — complete device-mode descriptor set (device
  descriptor VID `0x1209`/PID `0x0001`, CDC class, EP0 max packet 64, one
  configuration with two interfaces, four CDC functional descriptors, EP1
  interrupt IN 16 B, EP2 bulk OUT 64 B, EP3 bulk IN 64 B, US-English string
  descriptors "AINAOS"/"AINAOS CDC-ACM"/"0001").
- `tools/check_usb_descriptors.py` — validates the descriptor blob.
- `tests/unit/test_usb_descriptors.sh` — assembles, extracts `.rodata.usbdescr`,
  runs the checker, flips a descriptor byte to prove corruption rejection.
- `hal/usb_ep0.S` — EP0 control-transfer state machine (`USB_REQ_*` decode,
  `SET_ADDRESS`, `SET_CONFIGURATION`/`GET_CONFIGURATION`, `GET_DESCRIPTOR`,
  `GET_STATUS`, `SET_INTERFACE`/`GET_INTERFACE`, CDC `SET_LINE_CODING`/
  `GET_LINE_CODING`).
- `tests/unit/test_usb_ep0.sh` — drives full control transfers through the
  `usbtest` shell command against the fake register block (`-DUSB_EP0_TEST`).
- `hal/usb_endpoints.S` — EP1 interrupt IN, EP2 bulk OUT, EP3 bulk IN with
  MAXP/CSR programming and dynamic FIFO sizing; PIO data plane.
- `hal/usb_phy.S` — PERI USB0 clock ungate, PERICFG reset pulse,
  `usb_phy_poweron` register sequence at `0x11210800+off`.
- HS slew-rate calibration (`usb_hs_slew_cal`), BC1.2 charger-type detection
  (`hal/usb_bc12.S`), Mentor HSDMA endpoint DMA (`hal/usb_dma.S`).
- `hal/usb_cdc.S` — `usb_cdc_service()` pumps EP0 and moves EP2 bulk OUT bytes
  into the shell UART RX ring, drains a 2048-byte TX ring to EP3.

### Done (active MU3D path, build-checked only)

- `hal/usb_mu3d.S` — power, clock, U2 recovery/calibration, digital reset.
- `hal/usb_mu3d_gadget.S` — distinct MU3D EP0 and CDC endpoint PIO backend.
- `platform/mt6795/platform_init.S` — MT6795 boot wiring selects MU3D backend.
- Shell polling service asserts soft-connect on first poll, then polls EP0,
  EP2 OUT, EP3 IN.
- DMA and QMU are not enabled. The USB0 MUSB fake-register path remains separate
  for QEMU protocol tests.

### Still require target evidence (no hardware enumeration test yet)

- Capture live `EP0CSR`, `EPISR`, `EPIER`, USB2 common interrupt, `DEVICE_CONF`,
  and endpoint CSR values after reset on the BLU Pure XL.
- Confirm PHY U2-only/device-mode settings; soft-connect → host-visible
  full/high-speed attach.
- Verify address assignment, descriptor enumeration, `SET_LINE_CODING`,
  `SET_CONTROL_LINE_STATE`, bulk OUT input, bulk IN shell output with a host.
- EP1 sends the 10-byte CDC SERIAL_STATE notification (DCD+DSR set) while
  configured; confirm host handling and notification timing on Windows/Linux.
- Check whether the PureXL board requires PHY trim/efuse application; the
  inspected project PHY source reads no devinfo and writes no VUSB trim.
- Verify reconnect after physical unplug, bus reset, and TWRP recovery.

## Hard failure captured (2026-12-25)

The 94,208-byte diagnostic AINAOS boot image was written to partition p7 from
TWRP. expdb records 678–706 show `platform_init done` at 4.279 s, scheduler
initialization, shell task creation, and completed touch probing — so the
image booted normally. The host saw no ADB/USB serial device after reboot: **a
hardware USB gap, not a boot-image packaging failure.**

`usb_infra_clock_on()` leaves both `MT_CG_INFRA_USB` and
`MT_CG_INFRA_USB_MCU` disabled because their bit numbers are still unknown.
No clock bits were guessed or changed during the check.

### Source notes

The MU3D port source map and extracted register facts came from the vendor MT6795
kernel tree (`viscropst/android_kernel_mediatek_mt6795`, `master`) — see the
former `docs/hardware/mt6795-mu3d-sources.md` file list for the vendor headers
and driver files used. The upstream `master` branch is mutable; record the exact
upstream commit SHA when it is next available locally.

## Connection to #106 (fastboot cache loop)

After CDC-ACM is available over the active MU3D path, fastboot can use its
vendor-specific bulk endpoint protocol for **fastboot cache flashing**
(`fastboot flash cache stage2.img` + `fastboot reboot`).
