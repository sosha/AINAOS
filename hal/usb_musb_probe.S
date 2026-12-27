// USB0 MUSB fake-MMIO / read-only probe helper (#58 Phase 1 spike)
// Provides musb_probe_selftest to read DEVCTL/POWER from 0x11200000
// via direct load (no MMIO guard applied).

.global musb_probe_selftest
.text

musb_probe_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Probe base 0x11200000 (USB0 MUSB HDRC)
    movz x0, #0x0000
    movk x0, #0x1120, lsl #16

    // Read DEVCTL (offset 0x08) via direct load (no MMIO guard applied)
    ldrb w1, [x0, #0x08]
    mov x0, x1

    ldp x29, x30, [sp], #16
    ret
