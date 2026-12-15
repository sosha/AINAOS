# MT6795 USB Scoping and CDC-ACM Gap Analysis (#58)

This document analyses the hardware blocks, register mappings, and architectural requirements for implementing a cable-only debug and data channel (MUSB USB0 at `0x11200000` + CDC-ACM serial) to support fastboot-loop iteration (#106) and terminal logging on the BLU Pure XL (MediaTek MT6795).

---

## 1. Hardware Blocks & Register Map (Verified from Stock DTB)

MT6795 includes two distinct USB controller architectures in its memory map:

| Block | Base Address | Size | Description | Target Use in AINAOS |
|---|---|---|---|---|
| **USB0 (MUSB)** | `0x11200000` | `0x10000` | Mentor Graphics MUSB HDRC (USB2.0 OTG) | **Primary target for CDC-ACM serial and fastboot** |
| **USB3 / SSUSB** | `0x11270000` | `0x10000` | SuperSpeed USB host/device controller (`ssusb_base`) | High-speed storage / future expansion |
| **USB3_SIF / SIF2** | `0x11280000` / `0x11290000` | `0x1000` | System Interface / PHY configuration blocks | PHY power and clock tuning |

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
   - USB0 interrupt is GIC SPI **73** (`interrupts = <0 73 0x8>`) — confirmed
     in the kernel DTS, the Lineage/TWRP shipped DTBs, and the stock
     `boot.img` DTB extracted 2026-12-14 (all three byte-identical DTB,
     md5 `f4d5136b…`; see `lineage-kernel.md` §11). An earlier SPI 154
     stock-DTB claim had no supporting artifact and is retracted.
   - In AINAOS, initial bring-up can use a polled driver (`usb_poll` / status polling) before wiring GIC SPI 73, matching the UART bring-up pattern.

---

## 3. Phased Implementation Plan for #58

### Phase 1: PHY Clock & Reset Unlock (Read-Only Probing)
- Map `0x11200000` through guarded accessors (`peek`/`poke` or direct MMIO).
- Verify readback of `DEVCTL` and power registers after releasing USB reset bits in PERICFG.
- Clock-gate unlock recovered from generic MTK source
  (`drivers/misc/mediatek/mach/mt6795/mt_clkmgr.c` in
  `STUFF/MTK SOURCE CODE/MT6795.kernel-master.zip`): PERICFG base is
  `0x10003000` (DTB `PERICFG@0x10003000`, not 0x10001000). The PERI
  clock-gate group uses PDN0_SET `+0x08` (write mask = gate OFF),
  PDN0_CLR `+0x10` (write mask = ungate), PDN0_STA `+0x18` (status).
  `MT_CG_PERI_USB0` is bit 10 → ungate by writing `0x400` to
  `0x10003010`; ungated state reads bit10=0 in STA at `0x10003018`.
  USB0's clock parent mux is `MT_MUX_USB30` (clkmgr table).
  Reset-release sequencing lives in the musb probe path (next step).

### Phase 2: Endpoint 0 Enumeration (Control Transfers)
- Implement MUSB interrupt/polling handler for USB reset and setup packets on Endpoint 0.
- Handle standard USB requests (`GET_DESCRIPTOR`, `SET_ADDRESS`, `SET_CONFIGURATION`).

### Phase 3: CDC-ACM Class Driver (Virtual COM Port)
- Implement Communications Device Class (CDC) Abstract Control Model (ACM) descriptors:
  - Communication Interface (Control Endpoint + Interrupt IN).
  - Data Interface (Bulk IN + Bulk OUT endpoints).
- Respond to line coding requests (`SET_LINE_CODING`, `GET_LINE_CODING`).

### Phase 4: `usb shell` Integration
- Hook Bulk OUT/IN buffers to the AINAOS shell ring buffer, exposing `usb shell` alongside the UART console.

### Phase 2 status (2026-12-11)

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

Not done (needs the device or a register map we do not hold):

- Bulk endpoint programming (EP1 interrupt IN, EP2/EP3 bulk) and the
  MUSB endpoint interrupt handler (SPI 73) — the EP0 engine above is
  poll-driven and EP0-only.
- Silicon confirmation of the real HDRC register path (`0x11200000`):
  the QEMU fake validates protocol logic, not hardware behaviour.
- USB PHY clock/reset-unlock in PERICFG (`0x10003000` region; clock
  gate bit for USB0 recovered from mt_clkmgr.c — see Phase 1 above).
  The offsets in section 1 are read-only probe targets, not yet confirmed writes; this
  is the same class of gap as the charger AUXADC path in
  `docs/hardware/power.md` and needs a hardware session before code that
  pokes them can be trusted.

Until the bulk endpoints and PHY/clock unlock exist, the descriptor
blob plus EP0 engine still cannot enumerate on hardware: the blob is
validated by the host test and the EP0 state machine by the QEMU fake
regfile test, but nothing enumerates yet. Phase 1's
`musb_probe_selftest` remains the only code that touches `0x11200000`
on silicon. See `usb-phase3-blocker.md` for the Phase 3 status.

---

## 4. Connection to #106 (Fastboot Cache Loop)
While CDC-ACM provides a serial console over USB, the ultimate goal for firmware iteration is **fastboot cache flashing** (`fastboot flash cache stage2.img` + `fastboot reboot`). Fastboot requires a vendor-specific bulk endpoint protocol over USB0. This scoping document establishes the foundational MUSB driver layer upon which both CDC-ACM (`#58`) and the fastboot command processor (`#106`) rely.

