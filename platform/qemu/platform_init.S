// platform/qemu/platform_init.S — QEMU virt board constants (Phase 2).
//
// Compiled only when PLATFORM=qemu (Makefile excludes platform/mt6795/).
// Same board-table symbols as the MT6795 file, QEMU values:
//   board_mm_init()  -> SHM 0x58000000 + 16 MiB, backbuffer 0x59000000
//                       (identical layout, inside QEMU virt RAM; the
//                       SHM-end <= backbuffer-start guard still applies)
//   board_irq_init() -> g_board_uart_intid (33 = PL011 SPI 1 + 32) /
//                       g_board_timer_ppi (30), returns 33 in x0.
// platform_init() is a no-MMIO stub: there is no LK/OVL0 on QEMU. The
// fake framebuffer path is preserved — tests set a RAM framebuffer
// with fb_set_mode (shell `ui <addr>`) and render through the bridge.

.section .bss
.balign 8
.global g_board_uart_intid
g_board_uart_intid:
    .zero 4                          // QEMU PL011 RX INTID (SPI 1 + 32)
.global g_board_timer_ppi
g_board_timer_ppi:
    .zero 4                          // physical timer PPI (architectural 30)
.global g_board_shm_base
g_board_shm_base:
    .zero 8
.global g_board_shm_size
g_board_shm_size:
    .zero 8
.global g_board_backbuffer_base
g_board_backbuffer_base:
    .zero 8
.global g_board_backbuffer_size
g_board_backbuffer_size:
    .zero 8

.section .text
.align 4

// board_mm_init() — same guard as MT6795: SHM end must not pass the
// backbuffer start. On violation, park forever.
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

// board_irq_init() -> x0 = g_board_uart_intid. Idempotent.
.global board_irq_init
.type board_irq_init, @function
board_irq_init:
    mov w10, #33                     // QEMU virt PL011 SPI 1 + 32
    adrp x9, g_board_uart_intid
    add x9, x9, :lo12:g_board_uart_intid
    str w10, [x9]
    mov w10, #30                     // PPI 30, architectural physical timer
    adrp x9, g_board_timer_ppi
    add x9, x9, :lo12:g_board_timer_ppi
    str w10, [x9]
    mov x0, #33
    ret

.global platform_init
.type platform_init, @function
platform_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl board_mm_init
    // Publish the QEMU fake framebuffer mode (1440x2560 RGBA8888 at
    // 0x48000000 — the same mode the shell `ui <addr>` command sets),
    // so fb_info/SYS_FB_INFO and the first fb_ui_render work without
    // an interactive `ui` command (EL0 draw path, #56).
    movz x0, #0x4800, lsl #16        // 0x48000000
    mov x1, #1440
    mov x2, #2560
    mov x3, #5760
    bl fb_set_mode
    bl board_irq_init                // x0 = 33 (ignored; start.S re-reads it)
    ldp x29, x30, [sp], #16
    ret
