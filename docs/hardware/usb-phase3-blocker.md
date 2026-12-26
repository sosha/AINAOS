# USB Phase 3 Blocker Report (#58)

Status: generic MUSB EP0, endpoint, IRQ, PHY, DMA, and CDC logic is
implemented and QEMU-validated against fake regfiles. That backend targets
standalone USB0 at `0x11200000`. TWRP runtime evidence shows the Pure XL's
live UDC is instead the MUSB-compatible device core under SSUSB/MU3D at
`0x11270000`, bound through `musb-mtu3d` and `musb-hdrc`. The generic MUSB
backend therefore cannot enumerate on the device. A separate MU3D board
sequence and USB2 EP0/CDC PIO path are now implemented, but they have not
been exercised on the phone. See `mt6795-mu3d-sources.md` for source links
and register details, and `usb-scoping.md` for device evidence.

## What is done (host-side, QEMU-representable)

- The Phase 2 device-mode descriptor blob is in `hal/usb_descriptors.S`
  (`.rodata.usbdescr`): device descriptor (VID `0x1209`, PID `0x0001`),
  one configuration with two interfaces, the four CDC functional
  descriptors (header, call management, ACM, union), and the three
  endpoints the ACM profile needs (`0x81` interrupt IN 16 B, `0x02`
  bulk OUT 64 B, `0x82` bulk IN 64 B), plus US-English UTF-16LE string
  descriptors.
- `tools/check_usb_descriptors.py` validates the blob (lengths, the
  descriptor chain against `wTotalLength`, CDC subtype order, interface
  class/subclass/protocol, the endpoint map, the strings).
- `tests/unit/test_usb_descriptors.sh` (part of `make test`) assembles
  the file, extracts `.rodata.usbdescr`, runs the checker, and flips a
  descriptor byte to prove corruption is rejected.

## Generic USB0 MUSB work already in tree

The descriptor blob, fake-MUSB EP0 state machine, standard MUSB
CSR/FIFO setup, CDC bridge, and MUSB USB0 PHY path are useful work for the
separate `0x11200000` block. Their fake-register tests establish protocol
behavior only; they do not validate the live MU3D UDC.

## What is missing for the active MU3D path

The descriptors are reused by a separate U3D implementation.
`hal/usb_mu3d.S` contains the board power/clock/U2 PHY setup and digital
reset. `hal/usb_mu3d_gadget.S` contains EP0 and CDC PIO handling. MT6795
`platform_init` now uses that path instead of standalone USB0 MUSB.

1. **MU3D/SSUSB board power and PHY bring-up** for the active
   `0x11270000` controller. `hal/usb_mu3d.S` now contains
   `usb_mu3d_board_power_clock_init`, `usb_mu3d_u2_recover_calibrate`, and
   `usb_mu3d_vendor_init`. They program MT6332 VUSB33 and MT6331 VUSB10,
   wait for the PMIC enable status, enable the AD_SSUSB_XTAL_CK and USB30
   top/peripheral gates, switch the U2 PHY out of UART/isolation state, and
   run the vendor FM based HS slew calibration with the vendor fallback.
   The PureXL `gionee6795_lwt_l1` vendor PHY source sets VUSB10 to 1.0 V but
   contains no devinfo/efuse read or VUSB calibration-field write. The
   generic MTK efuse sequence is not board-specific evidence, so this port
   intentionally does not guess an efuse index or write the PHY calibration
   field. Confirm the board's efuse requirement from silicon documentation
   or a register dump before adding it.
2. **MU3D protocol validation and edge cases.** The backend handles EP0
   descriptors, address/configuration, line coding and control-line state,
   plus EP2 OUT and EP3 IN PIO. EP1 sends the CDC SERIAL_STATE notification
   when configuration state changes. SPI 122 is routed through the GIC;
   the IRQ top half drains MU3D child status and latches USB2 events for the
   shell service, which continues endpoint work outside IRQ context.
3. **Hardware acceptance:** capture live CSR values, enumerate CDC-ACM,
   validate shell traffic and line coding, then test bus reset, unplug,
   replug and recovery from TWRP.

The reference vendor implementation is under
`drivers/misc/mediatek/mu3phy/mt6795/mtk-phy-asic.c` and
`drivers/misc/mediatek/mu3d/` in the PureXL-relevant MT6795 kernel tree. Its
`mu3d_hal_hw.h` selects PIO for the device endpoint path and includes the
U3D MAC, endpoint-control, USB2, and IPPC register headers from
`drivers/misc/mediatek/ssusb/include/mu3d/`. Port register offsets from
those headers and the board's DT resources; do not use the unrelated
standalone MUSB offsets. The generic vendor header's `USB_IRQ` constant is
not the board mapping: use the Pure XL DT SPI 122 confirmed by TWRP.

## QEMU limits

QEMU `virt` has no MT6795 MU3D device model. The current tests model the
separate standard MUSB register block and cannot prove U3D behavior. A fake
MU3D regfile remains useful for repeatable protocol checks; silicon
enumeration is still the acceptance gate.

## Kernel-tree update (2026-12-13; standalone USB0 MUSB path)

The LineageOS MT6795 kernel tree (`docs/hardware/lineage-kernel.md` §4)
supplies register details for the separate USB0 MUSB path. Those details
are not the active MU3D UDC backend described above.

- **PERICFG reset:** RMW bit29 of `PERICFG+0x00` (phys `0x10003000`):
  set, hold 10 ms, clear, then PHY power-on, then
  `USB_L1INTM=0x105`, `INTRTXE=1`, `INTRUSBE=0xF7`
  (`usb20_otg_if.c:120-135`, verified verbatim).
- **PHY window:** byte registers at `0x11210800 + offset`. Power-on
  (`usb20_phy.c:316-356`): clock on + 50 µs; clear force-UART
  (`0x6B/0x04`, `0x6E/0x01`, `0x21/0x03`); BC11 SW off (`0x1A/0x80`);
  DP/DM 100K pulls off (`0x22`); OTG enable (`0x20/0x10`); release
  force-suspend (`0x6A/0x04`) + 800 µs; force device mode
  (`0x6C` CLR 0x10/SET 0x2E, `0x6D=0x3E`). HS slew-rate calibration and
  BC1.2 detect sequences are in the same file.
- **Standalone USB0 IRQ:** GIC SPI **73** in the DTS and shipped DTBs.
  This is not the live UDC interrupt.
- **Live MU3D IRQ:** the SSUSB node names GIC SPI **122** for `musb-hdrc`;
  TWRP shows Linux IRQ **154** for that handler. Linux's GIC mapping is
  `SPI + 32`, so these numbers agree. The USB3 host interrupt is SPI 123.
- **Context:** the vendor kernel config enables the MU3D/SSUSB gadget path
  at `0x11270000`; the current AINAOS implementation is for separate USB0
  at `0x11200000`. These are different register interfaces. The current
  unresolved standalone-MUSB INFRA clock bits do not establish the clocks
  required by MU3D.

## Next step

Boot the MT6795 image on the BLU Pure XL and capture MU3D EP0, endpoint,
USB2 common interrupt and device configuration registers during host
enumeration. Keep DMA/QMU disabled until PIO behavior is confirmed.

## Hardware evidence (2026-12-25)

The clock and PHY order is based on the `viscropst/android_kernel_mediatek_mt6795`
PureXL project source (`gionee6795_lwt_l1`): PMIC VUSB33/VUSB10, AP PLL
SSUSB crystal bits, `MT_CG_PERI_USB0` (whose parent is `MUX_USB30`), 50us
rail settle, PHYA VUSB10 switch, U2 isolation/UART/BC1.1 recovery, 800us
session settle, then U2 slew calibration. The calibration uses SIF FMCR0
`+0x100`, FM_OUT `+0x10c`, FRCK `+0x110`, `REF_CK=26`, and
`U2_SR_COEF_E60802=28`. A zero/timeout result writes SRCTRL=4, matching the
vendor routine. The board sequence and gadget path compile in the MT6795
build, but have not run against the phone. Polling, line coding, FIFO layout
and timing still need target measurement; see `mt6795-mu3d-sources.md` for
the source map and outstanding evidence.

The diagnostic image reached `platform_init done`, scheduled the shell, and
completed touch probing according to expdb read from TWRP. It did not appear
on the host as ADB or USB serial. In TWRP, the live UDC path is
`/sys/devices/bus.2/11270000.USB3/musb-hdrc`; the parent is bound to
`musb-mtu3d` and the UDC child to `musb-hdrc`. `/proc/interrupts` reports
Linux IRQ 154 for `GIC musb-hdrc`, confirming the DT GIC SPI 122 mapping.
Thus the kernel booted and the remaining enumeration failure is explained by
AINAOS initializing the separate USB0 MUSB block instead of the active MU3D
UDC. The original boot partition was restored and hash-verified afterward.
