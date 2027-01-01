// platform/mt6795/platform_init.S — MT6795 board constants + platform_init (Phase 2).
//
// Compiled only when PLATFORM=mt6795 (Makefile excludes platform/qemu/).
// Provides the board tables the generic kernel consumes at runtime:
//   board_mm_init()  -> g_board_shm_* / g_board_backbuffer_*
//                       (asserts SHM end <= backbuffer start)
//   board_irq_init() -> g_board_uart_intid (123 = UART0 SPI 91 + 32,
//                       stock DTB AP_UART0) / g_board_timer_ppi (30)
//                       and returns the UART INTID in x0.
// platform_init()     -> board_mm_init + board_irq_init + LK-framebuffer
//                        reuse probe + initial dashboard render.
//                       + Publish g_panel_s6e3ha0_ops to g_board_desc
//                       so sys_shutdown can send DCS DISPOFF/SLPIN before
//                       invoking PSCI.

.section .bss
.balign 8
.global g_board_uart_intid
g_board_uart_intid:
    .zero 4                          // MT6795 UART0 RX INTID (SPI 91 + 32)
.global g_board_timer_ppi
g_board_timer_ppi:
    .zero 4                          // physical timer PPI (architectural 30)
.global g_board_shm_base
g_board_shm_base:
    .zero 8                          // USER_SHM_PA (hal/mmu_hal.S)
.global g_board_shm_size
g_board_shm_size:
    .zero 8                          // 16 MiB SHM window (8 x 2 MiB cap)
.global g_board_backbuffer_base
g_board_backbuffer_base:
    .zero 8                          // offscreen composition buffer
.global g_board_backbuffer_size
g_board_backbuffer_size:
    .zero 8                          // 1440 * 2560 * 4 on this panel

.section .text
.align 4

.equ FB_DEF_STRIDE,   5760          // 1440 * 4 bytes
.equ FB_HARDCODED_BASE, 0xF1FC0000  // LK framebuffer PA (confirmed: TWRP dmesg fb_pa=0xf1fc0000)

// ---- Early boot visual diagnostics (no UART on hardware) ----
// fb_stripe_early(x0 = Y row start, x1 = color) draws a 32-row stripe
// at the hardcoded LK framebuffer base so a photo of the panel shows
// exactly how far platform_init got. No dependence on OVL0 registers
// (LK may not program them before kernel entry). Clobbers x20-x30.
.global fb_stripe_early
.type fb_stripe_early, @function
fb_stripe_early:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    mov x19, x0                      // x19 = Y start
    mov x20, x1                      // x20 = color

    // Use hardcoded LK framebuffer base
    mov x21, #FB_HARDCODED_BASE      // x21 = fb base
    mov x22, #FB_DEF_STRIDE          // x22 = stride (bytes)

.balign 4
.global board_mm_init
.type board_mm_init, @function
board_mm_init:
    movz x9, #0x5800, lsl #16        // SHM PA 0x58000000
    adrp x10, g_board_shm_base
    add x10, x10, :lo12:g_board_shm_base
    str x9, [x10]

    movz x11, #0x0100, lsl #16       // 16 MiB = 0x01000000
    adrp x10, g_board_shm_size
    add x10, x10, :lo12:g_board_shm_size
    str x11, [x10]

    movz x12, #0x5900, lsl #16       // board backbuffer 0x59000000
    adrp x10, g_board_backbuffer_base
    add x10, x10, :lo12:g_board_backbuffer_base
    str x12, [x10]

    movz x13, #0xE100, lsl #16       // 1440*2560*4 = 0x00E10000 bytes
    adrp x10, g_board_backbuffer_size
    add x10, x10, :lo12:g_board_backbuffer_size
    str x13, [x10]

    add x14, x9, x11                 // SHM end = base + size
    cmp x14, x12
    b.hi board_mm_fault              // SHM end > backbuffer start: refuse
    ret
board_mm_fault:
    b board_mm_fault

.global board_irq_init
.type board_irq_init, @function
board_irq_init:
    mov w10, #123                    // stock DTB AP_UART0 SPI 91 + 32
    adrp x9, g_board_uart_intid
    add x9, x9, :lo12:g_board_uart_intid
    str w10, [x9]
    mov w10, #30                     // PPI 30, architectural physical timer
    adrp x9, g_board_timer_ppi
    add x9, x9, :lo12:g_board_timer_ppi
    str w10, [x9]
    mov x0, #123
    ret

    // Publish g_panel_s6e3ha0_ops to g_board_desc so sys_shutdown can send
    // DCS DISPOFF/SLPIN before invoking PSCI. The panel send callback uses the
    // stock DSI0 base 0x1401B000.
    movz x0, #0xB000
    movk x0, #0x1401, lsl #16       // DSI0 @ 0x1401B000
    bl mtk_dsi_cmdq_bind
    adrp x0, mtk_dsi_cmdq_send
    add x0, x0, :lo12:mtk_dsi_cmdq_send
    bl s6e3ha0_bind_dsi
    adrp x9, g_board_desc
    add x9, x9, :lo12:g_board_desc
    adrp x10, g_panel_s6e3ha0_ops
    add x10, x10, :lo12:g_panel_s6e3ha0_ops
    str x10, [x9, #BD_OFF_PANEL_OPS_U64]

    // Active cable-facing UDC is SSUSB/MU3D at 0x11270000 (DT SPI 122),
    // not standalone USB0 MUSB. Bring up vendor rails/clocks/U2 PHY, then
    // start the MU3D EP0 + CDC PIO backend. No DMA/QMU is enabled.
    bl usb_mu3d_vendor_init
    cbnz x0, platform_usb_init_done
    bl usb_mu3d_gadget_init
    bl usb_cdc_init

platform_usb_init_done:
    // Probe LK DTB & active DISP_OVL0 framebuffer and render initial ainaUI HOME.
    bl fb_lk_probe
    bl fb_ui_render

    ldp x29, x30, [sp], #16
    ret
