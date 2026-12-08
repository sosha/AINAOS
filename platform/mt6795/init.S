// platform/mt6795/init.S — MT6795 platform bindings for AINAOS.
//
// This file is compiled only when PLATFORM != qemu (the Makefile passes
// -DUART_MT6795). It exposes the MT6795 memory-map constants so the
// drivers can be initialised from one place, and provides a stub
// `platform_init` hook for future eMMC/PMIC wiring.

.global platform_init
.type platform_init, @function
platform_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Probe LK DTB & active DISP_OVL0 framebuffer and render initial Slab-Metro UI.
    bl fb_lk_probe
    bl fb_ui_render

    ldp x29, x30, [sp], #16
    ret
