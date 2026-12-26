# MT6795 USB Scoping and CDC-ACM Gap Analysis (#58)

This document tracks the cable-facing USB device path on the BLU Pure XL (MediaTek MT6795) for CDC-ACM serial and fastboot-loop iteration (#106). Earlier work targeted the standalone USB0 MUSB block; a TWRP runtime check now shows that the live gadget is the MUSB-compatible device core inside the SSUSB/MU3D block instead.

---

## 1. Hardware Blocks & Register Map (Verified from Stock DTB)

MT6795 includes two distinct USB controller architectures in its memory map:

| Block | Base Address | Size | Description | Target Use in AINAOS |
|---|---|---|---|---|
| **USB0 (MUSB)** | `0x11200000` | `0x10000` | Separate Mentor Graphics USB2 MUSB HDRC block; GIC SPI 73 in the DTS | Existing AINAOS MUSB implementation; not the active TWRP UDC |
| **USB3 / SSUSB (MU3D)** | `0x11270000` | `0x10000` | MediaTek SSUSB device/host controller; TWRP binds `musb-mtu3d` with a `musb-hdrc` UDC child | **Cable-facing device path to implement for CDC-ACM** |
| **USB3_SIF / SIF2** | `0x11280000` / `0x11290000` | `0x10000` each | SSUSB system-interface and PHY windows | MU3D clock, power, reset, and PHY sequence |

### USB0 (MUSB) Register Layout (Standard Mentor Graphics / MTK Wrapper offsets)
- Base: `0x11200000`
- `FADDR` (Function Address): offset `0x00`
- `POWER` (Power Management): offset `0x01`
- `INTRTX` / `INTRRX` / `INTRTXE` / `INTRRXE`: offsets `0x02` - `0x07`
- `DEVCTL` (Device Control): offset `0x08`
- `INDEX` (Endpoint Index): offset `0x0E`
- FIFO RAM Window: offsets `0x400` - `0x7FF` (Endpoints 0 through max configured)

---

## 2. Hardware Blocks on MT6795

1. **PHY & Clocks:**
   - Requires powering up the USB PHY via the INFRACFG / PERICFG clock manager (`TOP_CKGEN` or `INFRA_TOPAXI_PROTECT`).
   - `USB0` expects a 26 MHz crystal clock (`f_f26m_ck`) and PLL stabilization before endpoint registers respond.
2. **Interrupts:**
   - Standalone USB0 MUSB uses GIC SPI **73** in the DTS.
   - The SSUSB `USB3@0x11270000` node names its MU3D/MUSB interrupt as GIC
     SPI **122**. TWRP reports Linux IRQ **154** for `musb-hdrc`; Linux maps
     GIC SPI 122 to IRQ 154 (SPI + 32). This is the interrupt for the live
     cable-facing UDC observed on this device.

---

## 3. Phased Implementation Plan for #58

### Phase 1: MU3D clock, power, reset, and PHY baseline
- Model the active `0x11270000` SSUSB/MU3D path, including its SIF windows at
  `0x11280000` and `0x11290000`; keep the separate USB0 MUSB driver distinct.
- Use the vendor MU3D init sequence and exact clock/regulator dependencies.
  Do not retarget standard MUSB offsets to the SSUSB base: MU3D uses U3D MAC
  registers and endpoint/FIFO programming.
- Resolve SSUSB top-clock, PERI USB0, PHY reference, and regulator setup
  from the vendor `musb-mtu3d` path. The existing PERICFG bit-10 and
  `0x11210800` PHY sequence is specific to standalone USB0 MUSB and must not
  be assumed sufficient for MU3D.

### Phase 2: MU3D Endpoint 0 Enumeration (Control Transfers)
- Implement U3D device reset, USB2 common events, and EP0 setup/data/status
  handling using the MU3D register map.
- Serve standard USB requests (`GET_DESCRIPTOR`, `SET_ADDRESS`,
  `SET_CONFIGURATION`) from the existing descriptor table.

### Phase 3: CDC-ACM Class Driver (Virtual COM Port)
- Implement Communications Device Class (CDC) Abstract Control Model (ACM) descriptors:
  - Communication Interface (Control Endpoint + Interrupt IN).
  - Data Interface (Bulk IN + Bulk OUT endpoints).
- Respond to line coding requests (`SET_LINE_CODING`, `GET_LINE_CODING`).

### Phase 4: `usb shell` Integration
- Hook Bulk OUT/IN buffers to the AINAOS shell ring buffer, exposing `usb shell` alongside the UART console.

### Generic USB0 MUSB backend status (2026-12-11)

The work below implements the separate USB0 MUSB register interface. It is
host-tested against a fake MUSB regfile and remains useful for that block,
but it does not implement the live cable-facing MU3D device path identified
above. None of these fake tests proves USB enumeration on the Pure XL.

The spec-fixed half of Phase 2/3 is in tree; the silicon-dependent half is not.

Done:

- `hal/usb_descriptors.S` holds the complete device-mode descriptor set in
  its own `.rodata.usbdescr` subsection: device descriptor (VID `0x1209` /
  PID `0x0001`, the pid.codes prototype pair, CDC class, EP0 max packet 64),
  one configuration with two interfaces, the four CDC functional
  descriptors (header, call management, ACM, union), and the three
  endpoints the ACM profile needs:
  - `0x81` interrupt IN, 16 B, used for `SerialState` notifications;
  - `0x02` bulk OUT, 64 B, host -> device data;
  - `0x82` bulk IN, 64 B, device -> host data.
  String descriptors are US-English (`0x0409`) UTF-16LE:
  "AINAOS", "AINAOS CDC-ACM", "0001".
- `tools/check_usb_descriptors.py` walks the blob and validates lengths,
  the descriptor chain against `wTotalLength`, the CDC subtype order,
  interface class/subclass/protocol, the endpoint map, and the strings.
- `tests/unit/test_usb_descriptors.sh` (part of `make test`) assembles the
  file, extracts `.rodata.usbdescr`, runs the checker, and flips a
  descriptor byte to prove corruption is rejected.

Done (validated against a fake MUSB HDRC regfile on QEMU):

- EP0 control-transfer state machine (`hal/usb_ep0.S`): `USB_REQ_*`
  decode, `SET_ADDRESS`, `SET_CONFIGURATION`/`GET_CONFIGURATION`,
  `GET_DESCRIPTOR` served from the tables above, `GET_STATUS`,
  `SET_INTERFACE`/`GET_INTERFACE`, and CDC `SET_LINE_CODING`/
  `GET_LINE_CODING` state. The sequences mirror the kernel BSP gadget
  EP0 code (`musb_gadget_ep0.c`): SETUP read + `SVDRXPKTRDY` ack +
  `RXPKTRDY` poll, ≤64 B IN packets with `TXPKTRDY`/`DATAEND`,
  `SENDSTALL` on unknown requests. `tests/unit/test_usb_ep0.sh`
  drives full control transfers through the `usbtest` shell command
  against the fake register block (`-DUSB_EP0_TEST`).

- Bulk/interrupt endpoint programming (`hal/usb_endpoints.S`): EP1
  interrupt IN (16 B), EP2 bulk OUT (64 B), EP3 bulk IN (64 B) with
  `TXMAXP`/`RXMAXP`, IN-endpoint `TXCSR = MODE|CLRDATATOG`
  (+`FLUSHFIFO` when `FIFONOTEMPTY`, written twice), dynamic FIFO
  sizing (`TXFIFOSZ`/`TXFIFOADD`/`RXFIFOSZ`/`RXFIFOADD`, static map
  EP1@64, EP2@80, EP3@144), and `INTRTXE`/`INTRRXE` enables — all
  mirroring `musb_gadget_enable`/`fifo_setup`. PIO data plane:
  `usb_ep_in` (≤maxp chunks, `TXPKTRDY` + `AUTOSET` while more
  remains) and `usb_ep_out` (`RXCOUNT` read + `RXPKTRDY` ack).
- SPI 73 interrupt handler: `usb_irq_handler` records pending
  TX/RX endpoint bits and `INTRUSB` events and write-back-clears
  the MUSB interrupt registers; `kernel/irq/irq.S` dispatches on
  `g_usb_irq` (INTID 105, published by `usb_irq_init`, GIC-routed
  on MT6795 only) exactly like the UART RX path.
- USB PHY clock/reset unlock (`hal/usb_phy.S`): PERI USB0 clock
  ungate (bit10 → `PERICFG+0x10`), PERICFG bit29 reset pulse
  (10 ms), and the verbatim `usb_phy_poweron` register sequence
  (force-UART/BC11/100K-pull-off, OTG enable, force-suspend
  release, force-device-mode) at `0x11210800+off`, followed by
  `L1INTM=0x105`, `INTRTXE=1`, `INTRUSBE=0xF7`. All three validated
  by `phy-clock`/`phy-reset`/`phy-poweron` cases in
  `test_usb_ep0.sh` against fake PERICFG/PHY cells.

- HS slew-rate calibration (`usb_hs_slew_cal`, verbatim
  `hs_slew_rate_cal`): ring-oscillator on, frequency-meter setup
  at PHY+0x700, valid-bit poll (3 s bound), `value` rounding math
  `(1024*48*28)/FM_OUT`, default 4 on timeout, slew nibble to
  `0x15`. Validated by the `hs-slew` case (both paths).
- BC1.2 charger-type detection (`hal/usb_bc12.S`): the kernel
  `hw_bc12_*` FSM over MT6332 PMIC registers via PWRAP
  (`CORE_CON0` fields, `STA_CON0` CMP_OUT, `CHR_CON16` RST, E1/E2
  CID encodings) with `Charger_Detect_Init/Release` equivalents
  (PERI clock + PHY `0x1A` BC11_SW_EN). Classifies SDP/CDP/DCP/
  nonstandard/Apple-2.1A; all five branches validated against a
  scripted fake PMIC (`bc12-*` cases). Source extracted to
  `reference/lineage-kernel/.../pmic_chr_type_det.c`.
- Mentor HSDMA endpoint DMA (`hal/usb_dma.S`): channel
  programming per `musbhsdma.c` `configure_channel` (addr/count
  then CONTROL with ENABLE|IRQEN|INCR16|ep|TRANSMIT|MODE1),
  gadget CSR handling (TX DMAENAB sans AUTOSET; RX
  AUTOCLEAR/DMAENAB/DMAMODE writes), INTR poll+ack completion,
  and the kernel-order abort sequence. Validated by
  `dma-tx`/`dma-rx`/`dma-abort` cases against the fake DMA window.
- Legacy standalone USB0 MUSB bring-up: `usb_boot_init()` (clock ungate →
  INFRA hook → reset pulse → PHY power-on → HS slew → EP0 →
  endpoints → `INTRUSBE=0xF7` restore → SPI 73 route). This is retained as
  the separate USB0 implementation and is no longer called by MT6795 boot.
- Legacy USB0 CDC-ACM data plane + shell bridge (`hal/usb_cdc.S`):
  `usb_cdc_service()` pumps EP0 (INDEX re-selected to 0 each call),
  then — only after SET_CONFIGURATION (`g_usb_ep0_config != 0`) —
  moves EP2 bulk OUT bytes into the shell UART RX ring
  (`uart_rx_push`) and drains a 2048-byte TX ring (teed from
  `uart_putc` when enabled) to EP3 in ≤64 B packets. RX/TX are
  pre-checked against RXCSR/TXCSR readiness so the pump never burns
  the ~10 ms endpoint poll timeouts per idle iteration; TX ring
  tail advances only on successful send. INTRUSB RESET/DISCONNECT
  (bits per stock `musb_regs.h`) deconfigure EP0 and flush the ring;
  RESET also reprograms the bulk endpoints, so host re-enumeration
  after replug needs no reboot. `SET_CONTROL_LINE_STATE`/
  `SEND_BREAK` are accepted as no-data CDC requests. The pump runs
  from the `shell_readline` idle loop and is a no-op until
  `usb_cdc_init()` in the standalone MUSB path. Validated
  by `cdc-tx`/`cdc-rx`/`cdc-reset` cases in `test_usb_ep0.sh`.

Implemented for the active MU3D path: MT6795 board clocks/rails/U2 PHY and
digital reset in `hal/usb_mu3d.S`; distinct EP0, FIFO layout and CDC PIO
handling in `hal/usb_mu3d_gadget.S`; shell polling dispatch in
`hal/usb_cdc.S`; and MT6795 boot wiring in `platform/mt6795/platform_init.S`.
Soft-connect is deferred until the shell polling service begins.
The data source map and extracted register details are in
[`mt6795-mu3d-sources.md`](mt6795-mu3d-sources.md). This implementation has
only been build-checked. Host enumeration, live CSR values, line coding,
disconnect/reconnect, and full-speed/high-speed behavior remain unverified
on the BLU Pure XL. CDC SerialState notifications and SPI 122 GIC routing are
not implemented; service currently polls from the shell idle loop.

### BLU Pure XL hardware check (2026-12-25)

The 94,208-byte diagnostic boot image (`04ed0d52...`) was written to
boot partition p7 from TWRP and its written image prefix matched the
build. The host saw no ADB or USB serial device after reboot. This was
initially reported as a boot failure, but the persistent expdb partition
shows otherwise: records 678–706 include `platform_init done` at 4.279 s,
scheduler initialization, shell task creation, and completed touch probing.
The kernel reached its normal shell boot path; only USB enumeration failed
or remained absent from the host. `usb_boot_init()` is called before the
`platform_init done` record, so it returned, but that does not prove the
controller or PHY was electrically initialized correctly.

This confirms a hardware USB gap rather than a boot-image packaging failure.
The most concrete unresolved item in this tree is that
`usb_infra_clock_on()` leaves both `MT_CG_INFRA_USB` and
`MT_CG_INFRA_USB_MCU` disabled because their bit numbers are still unknown.
The PERICFG/PHY/MUSB paths are also only fake-register validated. No clock
bits were guessed or changed during this check. The original boot partition
was restored from its full-size backup and SHA-256 verified afterward.

---

### BLU Pure XL hardware evidence (2026-12-25)

- The diagnostic AINAOS image reached `platform_init done`, created the
  scheduler and shell task, and completed the touch probe, according to
  records read from expdb after returning to TWRP. The image booted; its USB
  endpoint did not enumerate on the host.
- In TWRP, `/sys/class/udc/musb-hdrc` resolves under
  `/sys/devices/bus.2/11270000.USB3/musb-hdrc`. The parent driver is
  `musb-mtu3d`, the child UDC driver is `musb-hdrc`, and the parent DT node
  reports `compatible = mediatek,USB3`.
- TWRP `/proc/interrupts` reports Linux IRQ 154 for `GIC musb-hdrc`. The
  device-tree interrupt is SPI 122, which maps to Linux IRQ 154. This
  resolves the IRQ for the active SSUSB UDC and is separate from USB0's SPI
  73.
- AINAOS currently programs USB0 MUSB registers at `0x11200000`, its PHY
  window at `0x11210800`, and SPI 73. The deployed TWRP gadget is the U3D
  device path under `0x11270000`, with separate SIF windows and U3D-specific
  register/endpoint programming. Moving the current MUSB base address alone
  cannot make these register interfaces compatible.
- Next validation target: boot the MT6795 image, capture U3D EP0/endpoint and
  USB2 common interrupt registers during enumeration, then test CDC shell
  traffic and reconnect. Keep generic MUSB fake-register tests scoped to
  the separate USB0 block.

## 4. Connection to #106 (Fastboot Cache Loop)
After CDC-ACM is available over the active MU3D path, fastboot can use its vendor-specific bulk endpoint protocol for **fastboot cache flashing** (`fastboot flash cache stage2.img` + `fastboot reboot`).

