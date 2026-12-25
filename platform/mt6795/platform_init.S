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

// board_mm_init() — publish the MT6795 memory map and guard the
// SHM/backbuffer adjacency: SHM is 0x58000000 + 16 MiB = 0x59000000,
// exactly the historic backbuffer base, so the guard is end <= start.
// On violation, park forever rather than alias the framebuffer silently.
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

// board_irq_init() -> x0 = g_board_uart_intid. Idempotent; also called
// from boot/start.S before timer_init so g_board_timer_ppi is live for
// the timer route, and again on the shell path feeding uart_rx_init.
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

.global platform_init
.type platform_init, @function
platform_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    bl board_mm_init
    bl board_irq_init                // x0 = 123 (ignored; start.S re-reads it)

    // Active cable-facing UDC is SSUSB/MU3D at 0x11270000 (DT SPI 122),
    // not standalone USB0 MUSB. Bring up vendor rails/clocks/U2 PHY, then
    // start the MU3D EP0 + CDC PIO backend. No DMA/QMU is enabled.
    bl usb_mu3d_vendor_init
    cbnz x0, platform_usb_init_done
    bl usb_mu3d_gadget_init
    bl usb_cdc_init

platform_usb_init_done:
    // Probe LK DTB & active DISP_OVL0 framebuffer and render initial Slab-Metro UI.
    bl fb_lk_probe
    bl fb_ui_render

    ldp x29, x30, [sp], #16
    ret
