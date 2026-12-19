# USB Phase 3 Blocker Report (#58)

Status: EP0 engine, bulk/interrupt endpoints, SPI 73 IRQ handler,
PERICFG/PHY unlock + HS slew calibration, BC1.2 charger detection,
Mentor HSDMA DMA, and MT6795 boot-time bring-up implemented and
QEMU-validated against fake regfiles (`hal/usb_ep0.S`,
`hal/usb_endpoints.S`, `hal/usb_phy.S`, `hal/usb_bc12.S`,
`hal/usb_dma.S`, `tests/unit/test_usb_ep0.sh` — 23 cases).
Remaining: INFRACFG `MT_CG_INFRA_USB(_MCU)` clock bits (absent from
all local sources — sentinel-disabled mechanism only), the QMU/GPD
DMA engine (base offset `MUSB_QMUBASE` defined nowhere locally),
and all silicon confirmation. The register map is kernel-sourced
(see "Kernel-tree update" below) but silicon-unconfirmed. This
report records what was missing for Phase 3 (device-mode
CDC-ACM), what evidence unblocked it, and what remains. It
supplements `docs/hardware/usb-scoping.md` (Phase 1/2 status) and
does not replace it.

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
   *(Done: `hal/usb_ep0.S`, validated vs the fake regfile; silicon
   confirmation outstanding.)*
2. **MUSB CSR/FIFO programming and the endpoint interrupt handler** —
   program the CSR/FIFO window for endpoints 0x81/0x02/0x82 and handle
   endpoint interrupts (GIC SPI 73 — confirmed in kernel DTS and three
   shipped DTBs incl. stock `boot.img`, 2026-12-14; see
   `lineage-kernel.md` §11).
   *(Done: `hal/usb_endpoints.S` + dispatcher hook in
   `kernel/irq/irq.S`, validated vs the fake HDRC regfile;
   silicon confirmation outstanding.)*
3. **USB PHY clock/reset unlock in PERICFG** (`0x10003000` region per DTB;
   USB0 clock-gate bit recovered from mt_clkmgr.c — see usb-scoping.md Phase 1).
   The register offsets in `docs/hardware/usb-scoping.md` section 1 are
   read-only probe targets, not confirmed writes. This is the same class
   of gap as the charger AUXADC path recorded in
   `docs/hardware/power.md`: the map is unverified, so no code may poke
   those offsets yet.
   *(Done except INFRACFG clocks: `hal/usb_phy.S` implements the
   PERI ungate, bit29 reset pulse, and verbatim PHY power-on;
   validated vs fake PERICFG/PHY cells. The kernel's
   `MT_CG_INFRA_USB(_MCU)` bits are not in the extracted headers
   and remain unprogrammed; silicon confirmation outstanding.)*

## Why no host-side spike is possible

QEMU `virt` has no MUSB device model, so a "QEMU MUSB device-mode
enumeration spike" on the Phase 2 descriptors cannot be built here.
The only QEMU-visible USB code is the Phase 1 `musb_probe_selftest`
(read-only probing of `0x11200000`).
*(Update: the EP0 logic is instead validated against a fake HDRC
register block in-kernel — `hal/usb_ep0.S` under `-DUSB_EP0_TEST`,
driven by `tests/unit/test_usb_ep0.sh`. This validates the
control-transfer protocol, not hardware behaviour.)*

## Kernel-tree update (2026-12-13)

The LineageOS MT6795 kernel tree (`docs/hardware/lineage-kernel.md` §4)
supplies most of the previously-missing register map — item 3 above is
now substantially **unblocked on paper** (still silicon-unconfirmed):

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
- **IRQ resolved:** SPI **73** everywhere (this tree's DTS + ISR, the
  Lineage/TWRP shipped DTBs, and the stock `boot.img` DTB extracted
  2026-12-14 — all byte-identical, see `lineage-kernel.md` §11). The old
  SPI 154 claim is retracted. IDDIG is external EINT 63, level-low,
  64-unit debounce.
- **Context:** this tree's defconfig compiles MUSB **out** and uses
  MU3D/USB3 (`0x11270000`) instead — the in-tree reference gadget path
  is MU3D. Our descriptor blob targets the MUSB HDRC block, so the EP0/
  CSR/FIFO work (items 1–2) remains first-of-kind here even with the PHY
  map filled in; clock gating is clkmgr (`MT_CG_INFRA_USB*`) plus the
  PERI bit10 gate from `usb-scoping.md`.

## Next step

The EP0 state machine (`hal/usb_ep0.S`), bulk/interrupt endpoint
programming + PIO data plane + SPI 73 IRQ handler
(`hal/usb_endpoints.S`), PERICFG/PHY unlock + HS slew calibration
(`hal/usb_phy.S`), BC1.2 detection (`hal/usb_bc12.S`), Mentor
HSDMA DMA (`hal/usb_dma.S`), and MT6795 boot-time bring-up
(`usb_boot_init`, currently disconnected from `platform_init` until
the INFRA clock bits are recovered and silicon access is confirmed)
are implemented and
validated against fake register blocks on QEMU (23 cases in
`tests/unit/test_usb_ep0.sh`). Remaining for enumeration: silicon
confirmation of all register paths, the INFRACFG
`MT_CG_INFRA_USB(_MCU)` bits (absent from all local sources;
mechanism implemented with sentinel-disabled bits), and the
QMU/GPD engine base offset (undefined locally) — needing a
hardware session on the BLU Pure XL (#137) with the confirmed
offsets. Until then nothing enumerates on silicon, and #58
remains open with the "Not done" list in
`docs/hardware/usb-scoping.md`.
