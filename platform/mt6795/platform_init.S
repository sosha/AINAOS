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
    mov x25, #1440                   // width (pixels)
    mov x26, #32                     // rows remaining

    mov x27, x19                     // y = Y start
fb_stripe_row:
    subs x26, x26, #1                // rows--
    b.lt fb_stripe_done              // if counter < 0, done
    // row pointer = fb_base + y * stride
    mov x0, x27
    mul x0, x0, x22                  // y * stride
    add x0, x21, x0                  // + fb base
    mov x28, #0                      // x = 0
fb_stripe_col:
    cmp x28, x25
    b.hs fb_stripe_next_row
    str w20, [x0, x28, lsl #2]
    add x28, x28, #1
    b fb_stripe_col
fb_stripe_next_row:
    add x27, x27, #1                 // next row
    cbz x26, fb_stripe_flush         // if rows remaining == 0, flush
    b fb_stripe_row

    // Clean D-cache lines to PoC so the framebuffer scanout sees the
    // stripe immediately (same as fb_lk_draw_pattern).
fb_stripe_flush:
    mov x9, #32
    mul x9, x9, x22                  // total bytes = 32 * stride
    add x9, x21, x9                  // end address
    mov x10, x21
    bic x10, x10, #63                // 64-byte cache line aligned
1:
    cmp x10, x9
    b.hs 2f
    dc cvac, x10
    add x10, x10, #64
    b 1b
2:
    dsb sy

fb_stripe_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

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

    // ---- Diagnostic: platform_init entered — purple stripe at Y=20 ----
    mov x0, #20
    movz w1, #0x00FF
    movk w1, #0xFF00, lsl #16        // 0xFF0000FF purple
    bl fb_stripe_early

    bl board_mm_init
    bl board_irq_init                // x0 = 123 (ignored; start.S re-reads it)

    // USB0 device bring-up (#58) is disabled on the boot path for now:
    // PERICFG/PHY silicon access is unconfirmed and the INFRACFG
    // MT_CG_INFRA_USB(_MCU) gate bits are still unknown (see
    // docs/hardware/usb-scoping.md). Touching USB0 while those clocks
    // may be gated hung early boot before any framebuffer flush.
    // Re-enable only after the INFRA clock bits are recovered and the
    // USB PHY/controller registers are confirmed accessible on silicon.
    // bl usb_boot_init

    // ---- Diagnostic: after USB bring-up skip — green stripe at Y=40 ----
    mov x0, #40
    movz w1, #0xFF00
    movk w1, #0x00FF, lsl #16        // 0xFF00FF00 green
    bl fb_stripe_early

    // Probe LK DTB & active DISP_OVL0 framebuffer and render initial Slab-Metro UI.
    bl fb_lk_probe

    // ---- Diagnostic: after fb_lk_probe — blue stripe at Y=60 ----
    mov x0, #60
    movz w1, #0x0000
    movk w1, #0xFF00, lsl #16        // 0xFF0000FF blue
    bl fb_stripe_early

    bl fb_ui_render

    // ---- Diagnostic: after fb_ui_render — cyan stripe at Y=80 ----
    mov x0, #80
    movz w1, #0xFFFF
    movk w1, #0x0000, lsl #16        // 0xFF00FFFF cyan
    bl fb_stripe_early

    ldp x29, x30, [sp], #16
    ret
