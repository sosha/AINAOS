// platform/qemu/memmap.inc — Single source of truth for QEMU virt memory layout.
// Zero board addresses should appear outside platform/<board>/memmap.inc.

.ifndef AINAOS_QEMU_MEMMAP_INC
.equ AINAOS_QEMU_MEMMAP_INC, 1

.equ BOARD_RAM_BASE_PA,        0x40000000
.equ BOARD_RAM_SIZE,           0x20000000   // 512 MiB default QEMU RAM (-m 512M)
.equ BOARD_KERNEL_LOAD_PA,     0x40080000
.equ BOARD_RAM_DISK_PA,        0x46000000
.equ BOARD_FAKE_FB_PA,         0x48000000

.equ BOARD_USER_BIG_PA,        0x51000000
.equ BOARD_SHM_PA,             0x58000000
.equ BOARD_SHM_SIZE,           0x01000000   // 16 MiB
.equ BOARD_BACKBUF_PA,         0x59000000
.equ BOARD_BACKBUF_SIZE,       0x00E10000   // 1440 * 2560 * 4
.equ BOARD_BUDDY_BASE_PA,      0x5A000000
.equ BOARD_BUDDY_SIZE,         0x06000000   // 96 MiB (ends at 0x60000000)

// QEMU default leaves 0x60000000+ unused unless started with -m 1G;
// model arena defaults to 0 on -m 512M (tiny embedded GGUF runs in slab/buddy).
.equ BOARD_MODEL_ARENA_PA,     0x00000000
.equ BOARD_MODEL_ARENA_SIZE,   0x00000000

.equ BOARD_GICD_PA,            0x08000000
.equ BOARD_GICC_PA,            0x08010000
.equ BOARD_UART_PA,            0x09000000   // PL011
.equ BOARD_UART_INTID,         33           // SPI 1 + 32
.equ BOARD_TIMER_PPI,          30           // architectural physical timer

.endif
