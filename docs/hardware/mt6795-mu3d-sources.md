# MT6795 MU3D source notes

The MU3D port uses the PureXL-relevant MT6795 kernel source tree at
[`viscropst/android_kernel_mediatek_mt6795`](https://github.com/viscropst/android_kernel_mediatek_mt6795/tree/master).
These notes record the files used and the register facts extracted from them.
The repository's `master` branch is mutable; for a reproducible audit, record
the exact upstream commit SHA when it is next available locally.

## Source map

| Upstream source | Information used |
| --- | --- |
| [`include/linux/mu3d/hal/mu3d_hal_hw.h`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/include/linux/mu3d/hal/mu3d_hal_hw.h) | `PIO_MODE` / `BUS_MODE`, EP0 PIO selection, 26 MHz reference, SSUSB resource bases and included register headers. |
| [`include/linux/mu3d/hal/ssusb_dev_c_header.h`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/include/linux/mu3d/hal/ssusb_dev_c_header.h) | Device MAC EP0/endpoint CSR, FIFO, ISR/IER offsets, field bits and RX count. |
| [`include/linux/mu3d/hal/ssusb_epctl_csr_c_header.h`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/include/linux/mu3d/hal/ssusb_epctl_csr_c_header.h) | Device address register, endpoint reset, device speed and endpoint control fields. |
| [`include/linux/mu3d/hal/ssusb_usb2_csr_c_header.h`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/include/linux/mu3d/hal/ssusb_usb2_csr_c_header.h) | USB2 common interrupt status/enable and power management soft-connect/HS controls. |
| [`include/linux/mu3d/hal/ssusb_sifslv_ippc_c_header.h`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/include/linux/mu3d/hal/ssusb_sifslv_ippc_c_header.h) | SSUSB IP power/reset and U2-port controls. |
| [`drivers/misc/mediatek/mu3d/hal/mu3d_hal_usb_drv.c`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/drivers/misc/mediatek/mu3d/hal/mu3d_hal_usb_drv.c) | Device reset, endpoint setup, FIFO allocation, PIO FIFO reads/writes and interrupt initialization. |
| [`drivers/misc/mediatek/mu3d/drv/musb_gadget_ep0.c`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/drivers/misc/mediatek/mu3d/drv/musb_gadget_ep0.c) | EP0 SETUP/DATA/STATUS state machine and delayed SET_ADDRESS write to `U3D_DEVICE_CONF`. |
| [`drivers/misc/mediatek/mu3d/drv/musb_gadget.c`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/drivers/misc/mediatek/mu3d/drv/musb_gadget.c) | MUSB gadget endpoint queues layered over the MU3D CSR and PIO helper. |
| [`drivers/misc/mediatek/mu3d/drv/musb_init.c`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/drivers/misc/mediatek/mu3d/drv/musb_init.c) | Vendor initialization order: PHY init/recovery, slew calibration, SSUSB enable and device reset. |
| [`drivers/misc/mediatek/mu3phy/mt6795/mtk-phy-asic.c`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/drivers/misc/mediatek/mu3phy/mt6795/mtk-phy-asic.c) | MT6795 project PHY power/recovery and U2 slew-rate calibration. |
| [`drivers/misc/mediatek/mach/mt6795/mt_clkmgr_64.c`](https://github.com/viscropst/android_kernel_mediatek_mt6795/blob/master/drivers/misc/mediatek/mach/mt6795/mt_clkmgr_64.c) | AD_SSUSB_XTAL_CK staging and the PERI USB0 clock's MUX_USB30 parent. |

## Register map extracted from the vendor headers

The resource bases in `mu3d_hal_hw.h` are MAC `0x11270000`, SIF `0x11280000`
and project PHY SIF2 `0x11290000`. The device register window is MAC + `0x1000`
(`0x11271000`); EP control is MAC + `0x1800` (`0x11271800`); USB2 common
registers are MAC + `0x3400` (`0x11273400`). Do not apply standard MUSB
register offsets at these addresses.

Within the device window, `LV1ISR/IER` are `+0x00/+0x04`, `EPISR/EPIER` are
`+0x80/+0x84`, `EP0CSR` is `+0x100`, `RXCOUNT0` is `+0x108`, TX endpoint n
CSR0/1/2 starts at `+0x110 + (n-1)*0x10`, RX endpoint n CSR0/1/2/3 starts at
`+0x210 + (n-1)*0x10`, and FIFO n is `+0x300 + n*0x10`. EP0 has its own FIFO
at FIFO0. Vendor PIO reads use 32-bit FIFO words and unpack up to four bytes;
writes use 32-bit words with byte/halfword tail accesses.

EP0 uses 32-bit CSR fields: `SETUPPKTRDY` bit 17, `RXPKTRDY` bit 16,
`TXPKTRDY` bit 18, `DATAEND` bit 19, `SENTSTALL` bit 22, `SENDSTALL` bit 25,
and `AUTOCLEAR` bit 30. EP0 setup ready is distinct from data OUT ready; the
vendor EP0 handler checks `SETUPPKTRDY`, reads eight FIFO bytes, then W1C
acknowledges it. A SET_ADDRESS request is committed after the status stage by
writing `U3D_DEVICE_CONF[30:24]`.

`EPISR/EPIER` use bit 0 for EP0, bits `[15:1]` for TX EP1–15, bit 16 for
SETUPEND, and bits `[31:17]` for RX EP1–15. USB2 common interrupt status and
enable are `+0x1c/+0x18` in the USB2 window; reset/connect/disconnect are bits
2/4/5. `POWER_MANAGEMENT` is USB2 `+0x04`; soft-connect and HS-enable are
bits 6 and 5.

For the AINAOS CDC descriptor set, the current PIO allocation programs EP1
interrupt IN (16 bytes), EP2 bulk OUT (64 bytes), and EP3 bulk IN (64 bytes).
MU3D FIFO address fields are in 16-byte units; size values are the vendor
codes 4 for 16 bytes and 6 for 64 bytes. EP0's FIFO is separate.

## Current AINAOS implementation and remaining evidence

`hal/usb_mu3d.S` contains power, clock, U2 recovery/calibration and digital
reset. `hal/usb_mu3d_gadget.S` contains the distinct MU3D EP0 and CDC endpoint
PIO backend. MT6795 boot now selects this backend. The shell idle service
asserts soft-connect on its first poll, then polls EP0, EP2 OUT and EP3 IN.
DMA and QMU are not enabled. The existing
USB0 MUSB fake-register path remains separate for QEMU protocol tests.

The following still require target evidence before claiming reliable USB
enumeration:

- Capture live `EP0CSR`, `EPISR`, `EPIER`, USB2 common interrupt, `DEVICE_CONF`,
  and endpoint CSR values after reset on the BLU Pure XL.
- Confirm the PHY U2-only/device-mode settings and that soft-connect produces
  the expected host-visible full/high-speed attach. The implementation routes
  GIC INTID 154 (DT SPI 122) to the MU3D IRQ top half. It drains endpoint and
  USB2 child status; USB2 events are latched for the shell service while PIO
  endpoint work stays outside IRQ context.
- Verify address assignment, descriptor enumeration, `SET_LINE_CODING`,
  `SET_CONTROL_LINE_STATE`, bulk OUT input and bulk IN shell output with a host.
- EP1 sends the 10-byte CDC SERIAL_STATE notification with DCD and DSR set
  while configured and cleared on reset/disconnect. Confirm host handling and
  notification timing on Windows and Linux.
- Check whether the PureXL board requires any PHY trim/efuse application. The
  project PHY source inspected here does not read devinfo or write a VUSB trim;
  a generic MTK routine is insufficient evidence for applying one.
- Verify reconnect after physical unplug, bus reset and TWRP recovery. No
  hardware boot or USB enumeration test has been run for this change.

The actual BLU device-tree SPI 122 and TWRP binding evidence is recorded in
[`usb-scoping.md`](usb-scoping.md). The vendor header's generic `USB_IRQ=146`
is not used for this board.
