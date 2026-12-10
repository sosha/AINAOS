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
   - Stock DTB routes USB interrupts to GIC SPI `154` (`usb0_interrupt` or MUSB combined IRQ).
   - In AINAOS, initial bring-up can use a polled driver (`usb_poll` / status polling) before wiring GIC SPI 154, matching the UART bring-up pattern.

---

## 3. Phased Implementation Plan for #58

### Phase 1: PHY Clock & Reset Unlock (Read-Only Probing)
- Map `0x11200000` through guarded accessors (`peek`/`poke` or direct MMIO).
- Verify readback of `DEVCTL` and power registers after releasing USB reset bits in PERICFG.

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

---

## 4. Connection to #106 (Fastboot Cache Loop)
While CDC-ACM provides a serial console over USB, the ultimate goal for firmware iteration is **fastboot cache flashing** (`fastboot flash cache stage2.img` + `fastboot reboot`). Fastboot requires a vendor-specific bulk endpoint protocol over USB0. This scoping document establishes the foundational MUSB driver layer upon which both CDC-ACM (`#58`) and the fastboot command processor (`#106`) rely.

