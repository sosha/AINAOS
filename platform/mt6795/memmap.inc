// platform/mt6795/memmap.inc — Single source of truth for BLU Pure XL (MT6795) layout.
// Verified against docs/architecture/memory.md & docs/hardware/truth/MEMORY_MAP.md.
//
// Physical RAM (3 GB nominal DDR):
//   Region 1: 0x40000000 .. 0xEBFFFFFF = 0xAC000000 B (2.6875 GiB) CONFIRMED
//   Region 2: 0xF0200000 .. 0xF1FBFFFF = 0x01DC0000 B (29.75 MiB)  CONFIRMED
//
// MMIO note: MT6795 peripheral physical bases start at 0x10000000..0x14FFFFFF.
// Linux/LK also expose 0xF0000000 virtual aliases (e.g. DISP_PWM0 PA 0x1401E000
// vs VA alias 0xF401E000). Keep explicit _PA vs _VA suffixes everywhere!

.ifndef AINAOS_MT6795_MEMMAP_INC
.equ AINAOS_MT6795_MEMMAP_INC, 1

.equ BOARD_RAM_BASE_PA,        0x40000000
.equ BOARD_RAM_SIZE,           0xAC000000   // 2.6875 GiB confirmed primary bank
.equ BOARD_KERNEL_LOAD_PA,     0x40080000
.equ BOARD_RAM_DISK_PA,        0x46000000

.equ BOARD_USER_BIG_PA,        0x51000000
.equ BOARD_SHM_PA,             0x58000000
.equ BOARD_SHM_SIZE,           0x01000000   // 16 MiB
.equ BOARD_BACKBUF_PA,         0x59000000
.equ BOARD_BACKBUF_SIZE,       0x00E10000   // 1440 * 2560 * 4
.equ BOARD_BUDDY_BASE_PA,      0x5A000000
.equ BOARD_BUDDY_SIZE,         0x06000000   // 96 MiB (ends at 0x60000000)

// Dedicated 1 GiB GGUF model arena inside confirmed 2.6875 GiB System RAM.
// Fits gemma-3-270m (241 MiB), qwen2.5-0.5b (469 MiB), or tinyllama-1.1b (638 MiB)
// plus KV cache with large headroom clear of kernel, FB, SHM, and buddy slab.
.equ BOARD_MODEL_ARENA_PA,     0x60000000
.equ BOARD_MODEL_ARENA_SIZE,   0x40000000   // 1 GiB (ends at 0xA0000000)

// Confirmed LK framebuffer physical address
.equ BOARD_LK_FB_PA,           0xF1FC0000

// Peripheral MMIO physical bases (and documented LK VA aliases)
.equ BOARD_GICD_PA,            0x10221000
.equ BOARD_GICC_PA,            0x10222000
.equ BOARD_UART0_PA,           0x11002000
.equ BOARD_UART_INTID,         123          // AP_UART0 SPI 91 + 32
.equ BOARD_TIMER_PPI,          30           // architectural physical timer
.equ BOARD_TOPRGU_PA,          0x10007000
.equ BOARD_DISP_PWM0_PA,       0x1401E000
.equ BOARD_DISP_PWM0_VA_ALIAS, 0xF401E000
.equ BOARD_DISPSYS_PA,         0x14000000
.equ BOARD_DISP_OVL0_PA,       0x1400C000
.equ BOARD_SSUSB_MU3D_PA,      0x11270000

.endif
