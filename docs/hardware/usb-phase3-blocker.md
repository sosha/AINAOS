# USB Phase 3 Blocker Report (#58)

Status: generic MUSB EP0, endpoint, IRQ, PHY, DMA, and CDC logic is
implemented and QEMU-validated against fake regfiles. That backend targets
standalone USB0 at `0x11200000`. TWRP runtime evidence shows the Pure XL's
live UDC is instead the MUSB-compatible device core under SSUSB/MU3D at
`0x11270000`, bound through `musb-mtu3d` and `musb-hdrc`. The generic MUSB
backend therefore cannot enumerate on the device. The active U3D/MU3D device
mode backend, clock/PHY sequence, endpoint path, and IRQ handling remain to
be implemented and tested. See `docs/hardware/usb-scoping.md` for the
hardware evidence and corrected target.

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

The existing CDC descriptors can be reused, but the device-mode backend
must speak the U3D register and endpoint interface used by the live gadget.
`hal/usb_mu3d.S` now contains the vendor-derived SIF/MAC accessors and the
digital IP/device reset sequence. It is deliberately not called from
`platform_init`: the required analog power stage is not implemented yet.

1. **MU3D/SSUSB board power and PHY bring-up** for the active
   `0x11270000` controller. The vendor path enables top_usb30, peri-usb0,
   and reference clocks; enables VUSB33/VUSB10 (including efuse-based
   calibration); and initializes, recovers, and calibrates the U2 PHY.
   `usb_mu3d_digital_init` covers the subsequent IP/U2-port/device reset
   stage only. The board clock/regulator/PHY stage and its SIF2 details
   remain unresolved.
2. **U3D device-mode control path**: reset, USB2 common interrupts, EP0
   setup/data/status events, address/configuration, and descriptor responses.
3. **U3D endpoint/FIFO PIO path** for CDC bulk IN/OUT and interrupt IN,
   plus its interrupt dispatch on GIC SPI 122 (Linux IRQ 154).
4. **Hardware acceptance**: Windows sees the device, enumerates CDC-ACM,
   shell traffic works, and replug recovers without a reboot.

The reference vendor implementation is under
`drivers/misc/mediatek/ssusb/mu3d/` in the Android MTK 3.18 tree. Its
`mu3d_hal_hw.h` selects PIO for the device endpoint path and includes the
U3D MAC, endpoint-control, USB2, and IPPC register headers from
`drivers/misc/mediatek/ssusb/include/mu3d/`. Port register offsets from
those headers and the board's DT resources; do not use the unrelated
standalone MUSB offsets. The generic vendor header's `USB_IRQ` constant is
not the board mapping: use the Pure XL DT SPI 122 confirmed by TWRP.

## QEMU limits

QEMU `virt` has no MT6795 MU3D device model. The current tests model the
separate standard MUSB register block and cannot prove U3D behavior. Add a
fake U3D regfile for the new backend, then keep device enumeration as the
silicon acceptance gate.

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

Implement a separate MU3D backend from the vendor `musb-mtu3d` path:
U3D reset and event registers, EP0 protocol, endpoint FIFO PIO, and the
clock/PHY/power sequence. Start with USB2 CDC and avoid QMU until a tested
PIO path requires it. Build fake U3D register tests, then run an on-device
enumeration test. Keep the existing USB0 MUSB driver and tests separate.

## Hardware evidence (2026-12-25)

The diagnostic image reached `platform_init done`, scheduled the shell, and
completed touch probing according to expdb read from TWRP. It did not appear
on the host as ADB or USB serial. In TWRP, the live UDC path is
`/sys/devices/bus.2/11270000.USB3/musb-hdrc`; the parent is bound to
`musb-mtu3d` and the UDC child to `musb-hdrc`. `/proc/interrupts` reports
Linux IRQ 154 for `GIC musb-hdrc`, confirming the DT GIC SPI 122 mapping.
Thus the kernel booted and the remaining enumeration failure is explained by
AINAOS initializing the separate USB0 MUSB block instead of the active MU3D
UDC. The original boot partition was restored and hash-verified afterward.
