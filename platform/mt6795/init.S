// platform/mt6795/init.S — MT6795 platform bindings for AINAOS.
//
// This file is compiled only when PLATFORM != qemu (the Makefile passes
// -DUART_MT6795). It exposes the MT6795 memory-map constants so the
// drivers can be initialised from one place, and provides a stub
// `platform_init` hook for future eMMC/PMIC wiring.

    .global platform_init
    .type platform_init, @function
platform_init:
    // Nothing to do yet: GIC/UART bases are selected in boot/start.S via
    // the PLATFORM define. eMMC (msdc) and PMIC (mt6397) init will be
    // added here once their drivers land.
    ret
