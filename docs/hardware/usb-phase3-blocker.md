# USB Phase 3 Blocker Report (#58)

Status: blocked (silicon register map unknown). This report records why
Phase 3 (device-mode CDC-ACM) cannot be advanced from the tree alone,
and what evidence would unblock it. It supplements
`docs/hardware/usb-scoping.md` (Phase 1/2 status) and does not replace it.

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

## What is missing for Phase 3

Phase 3 adds the class *driver* behavior on top of the descriptor blob;
without the items below the blob is inert data (it is linked and
validated, but nothing enumerates).

1. **EP0 control-transfer state machine** — `USB_REQ_*` decode, `SET_ADDRESS`,
   `SET_CONFIGURATION`, `GET_DESCRIPTOR` served from the tables above,
   and the `SET_LINE_CODING` / `GET_LINE_CODING` state.
2. **MUSB CSR/FIFO programming and the endpoint interrupt handler** —
   program the CSR/FIFO window for endpoints 0x81/0x02/0x82 and handle
   endpoint interrupts (GIC SPI 154 per the stock DTB routes).
3. **USB PHY clock/reset unlock in PERICFG** (`0x10003000` region per DTB;
   USB0 clock-gate bit recovered from mt_clkmgr.c — see usb-scoping.md Phase 1).
   The register offsets in `docs/hardware/usb-scoping.md` section 1 are
   read-only probe targets, not confirmed writes. This is the same class
   of gap as the charger AUXADC path recorded in
   `docs/hardware/power.md`: the map is unverified, so no code may poke
   those offsets yet.

## Why no host-side spike is possible

QEMU `virt` has no MUSB device model, so a "QEMU MUSB device-mode
enumeration spike" on the Phase 2 descriptors cannot be built here.
The only QEMU-visible USB code is the Phase 1 `musb_probe_selftest`
(read-only probing of `0x11200000`).

## Next step

A hardware session on the BLU Pure XL (#137) with the confirmed PERICFG
clock/reset-unlock offsets, then the EP0 state machine and CSR/FIFO
programming can be implemented on top of the existing descriptor blob.
Until then, the descriptor blob stays validated-but-inert, and #58
remains open with the "Not done" list in `docs/hardware/usb-scoping.md`.
