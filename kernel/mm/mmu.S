// kernel/mm/mmu.S — AArch64 MMU and cache setup (EL1).
//
// Implements issue #20 [P2-01]: build page tables, configure MAIR/TCR,
// enable SCTLR_EL1.M/C/I with TLB invalidation, and provide mmu_dump.
//
// We use a single 4 KB-granule, 39-bit VA (512 GB), TTBR0 identity map built from
// 1 GB block descriptors at level 1 (512 entries). All 512 entries are populated:
// entry 0 maps device MMIO, entries 1-511 map Normal WB RAM.
//
//   VA 0x00000000-0x3FFFFFFF  Device-nGnRnE  (GIC, UART, MMIO)
//   VA 0x40000000-0x7FFFFFFF  Normal WB      (kernel + RAM, first 1 GB of RAM)
//   VA 0x80000000-0x7FFFFFFFFF Normal WB      (remaining RAM, up to 512 GB)
//
// Level-1 block descriptor encoding (ARM ARM D5-2509):
//   bits[1:0]   = 0b01 (Block)
//   bits[5:4]   = SH (0b11 = inner shareable for RAM)
//   bits[7:6]   = AP[2:1] (0b00 = EL0/EL1 RW)
//   bits[11:8]  = AttrIndex (0 = Device, 1 = Normal WB)
//   bit[10]     = AF (1)
//   bit[12]     = nG (0)
//   bits[47:12] = output address[47:12]
//
//   Device block (i=0):          PA=0      | AttrIdx=0 | AF | Block = 0x401
//   Normal WB block (i>=1):      PA=i<<30  | AttrIdx=1 | AF | SH=11 | Block = PA | 0x531

.equ DEVICE_BLOCK_ATTR,  0x401   // 0x00000000 | Attr0 | AF | Block
.equ NORMAL_BLOCK_ATTR,  0x531   // Attr1 | AF | SH=inner | AP=00 | Block

.section .bss
.align 12
mmu_l1_table:
    .zero 4096

.section .text
.align 4

// mmu_init — build the level-1 table and enable MMU/caches.
.global mmu_init
.type mmu_init, @function
mmu_init:
    adrp x0, mmu_l1_table
    add x0, x0, :lo12:mmu_l1_table

    mov x1, #0                   // i = 0
    mov x2, #512                 // 512 entries
    mov x6, #DEVICE_BLOCK_ATTR
    mov x7, #NORMAL_BLOCK_ATTR
1:
    lsl x3, x1, #30              // output address = i << 30 (1 GB per block)
    cmp x1, #1
    b.eq 2f                      // i == 1 -> Normal
    cmp x1, #0
    b.eq 3f                      // i == 0 -> Device
    // i >= 2: Normal WB
    orr x3, x3, x7
    b 4f
2:
    orr x3, x3, x7               // i == 1 -> Normal
    b 4f
3:
    orr x3, x3, x6               // i == 0 -> Device
4:
    str x3, [x0, x1, lsl #3]
    add x1, x1, #1
    cmp x1, #512
    b.lo 1b

    // The table is built; program the translation registers and turn on the
    // MMU/caches. Secondaries reuse this once CPU_ON starts them (issue #25).
    b mmu_enable
.size mmu_init, . - mmu_init

// mmu_enable — program MAIR/TCR/TTBR0 from the already-built table and enable
// M/C/I. Safe on a secondary core: it does not touch mmu_l1_table, only reads
// the base address, so the table core 0 built is shared read-only.
.global mmu_enable
.type mmu_enable, @function
mmu_enable:
    // MAIR: Attr0 = Device-nGnRnE (0x00), Attr1 = Normal WB (0xFF).
    movz x0, #0xFF00
    msr mair_el1, x0

    // TCR_EL1: T0SZ=25 (39-bit VA), IRGN0=WB, ORGN0=WB, SH0=inner, TG0=4K.
    movz x0, #0x3519
    msr tcr_el1, x0

    // TTBR0 = level-1 table base.
    adrp x0, mmu_l1_table
    add x0, x0, :lo12:mmu_l1_table
    msr ttbr0_el1, x0

    // Invalidate TLB and synchronise.
    dsb ishst
    tlbi vmalle1
    dsb ish
    isb

    // Enable MMU (M) + data cache (C) + instruction cache (I).
    mrs x0, sctlr_el1
    movz x1, #0x1005
    orr x0, x0, x1
    msr sctlr_el1, x0
    isb

    ret
.size mmu_enable, . - mmu_enable

// mmu_map_device(x0 = phys, x1 = size) — placeholder; static map is complete.
.global mmu_map_device
.type mmu_map_device, @function
mmu_map_device:
    ret

// mmu_map_ram(x0 = phys, x1 = size) — placeholder; static map is complete.
.global mmu_map_ram
.type mmu_map_ram, @function
mmu_map_ram:
    ret

// mmu_dump — print a summary over UART.
.global mmu_dump
.type mmu_dump, @function
mmu_dump:
    stp x29, x30, [sp, #-16]!    // save x30 (bl clobbers it)
    adr x0, msg_mmu
    bl uart_puts
    ldp x29, x30, [sp], #16
    ret

.size mmu_dump, . - mmu_dump

.section .rodata
msg_mmu:
    .asciz "MMU: enabled (1GB blocks, Normal WB RAM, Device MMIO)\r\n"