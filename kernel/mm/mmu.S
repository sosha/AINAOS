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
// Stage-1 block descriptor encoding (ARM ARM D5, lower attributes):
//   bits[1:0]   = 0b01 (Block)
//   bits[4:2]   = AttrIndx  (0 = Device, 1 = Normal WB)
//   bit[5]      = NS        (ignored for EL1&0 translations)
//   bits[7:6]   = AP[2:1]   (00 = EL1 RW / EL0 none, 01 = EL0/EL1 RW,
//                            10 = EL1 RO / EL0 none, 11 = EL0/EL1 RO)
//   bits[9:8]   = SH        (11 = inner shareable)
//   bit[10]     = AF        (1)
//   bit[11]     = nG        (1 = not global; per-address-space)
//   bits[47:12] = output address[47:12]
//
// The kernel identity map is AP=00: EL1 read/write, no EL0 access, and (unlike
// AP=01) executable at EL1. In the EL1&0 regime an EL0-writable page is XN for
// EL1, so kernel text must never be mapped AP=01.
//
//   Device (EL1-only):     AF | Block                             = 0x401
//   Normal WB (EL1-only):  AttrIdx1 | SH=inner | AF | Block       = 0x705
//   User Normal WB:        AttrIdx1 | SH=inner | AF | nG | AP=01 | Blk = 0xF45

.equ DEVICE_BLOCK_ATTR,  0x401
.equ NORMAL_BLOCK_ATTR,  0x705

// ---- user address space (#51) ------------------------------------------
// Each user task owns a 2 MB slab. The slab is reachable from EL0 at a fixed
// virtual window and from the kernel through its identity-mapped physical
// address (copy-in of the program).
//
//   VA 0x0000004000000000 + 2 MB  ->  PA 0x50000000 + id*2 MB
//
// Level-1 index 256 (0x4000000000 >> 30) points at a per-task level-2 table;
// entry 0 of that table maps the slab as a 2 MB block. Every other L2 entry is
// invalid, so an offset outside the slab faults instead of aliasing other RAM.
.equ USER_VA_BASE,   0x0000004000000000
.equ USER_L1_INDEX,  256
.equ USER_SLAB_SIZE, 0x200000
.equ USER_PA_BASE,   0x50000000
.equ USER_MAX_TASKS, 8
.equ USER_BLOCK_ATTR, 0xF45
.equ USER_TABLE_ATTR, 0x3

.section .bss
.align 12
mmu_l1_table:
    .zero 4096

// One level-1 clone and one level-2 table per user task. 4096 bytes each.
.align 12
user_l1_pool:
    .zero 4096 * USER_MAX_TASKS
.align 12
user_l2_pool:
    .zero 4096 * USER_MAX_TASKS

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

// user_space_create(x0 = task id) -> x0 = level-1 table base (identity VA/PA),
// or 0 if the id is out of range.
//
// Clones the kernel level-1 table (so kernel code, stacks, UART and the vectors
// stay mapped with EL1-only permissions) and replaces entry USER_L1_INDEX with
// a per-task level-2 table that maps this task's slab for EL0/EL1 RW.
.global user_space_create
.type user_space_create, @function
user_space_create:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    cmp x0, #USER_MAX_TASKS
    b.hs 9f

    mov x19, x0                      // id
    lsl x9, x0, #12

    adrp x20, user_l1_pool
    add x20, x20, :lo12:user_l1_pool
    add x20, x20, x9                 // x20 = this task's L1 table

    adrp x21, user_l2_pool
    add x21, x21, :lo12:user_l2_pool
    add x21, x21, x9                 // x21 = this task's L2 table

    // Clone the kernel table.
    adrp x9, mmu_l1_table
    add x9, x9, :lo12:mmu_l1_table
    mov x10, #0
1:
    ldr x11, [x9, x10, lsl #3]
    str x11, [x20, x10, lsl #3]
    add x10, x10, #1
    cmp x10, #512
    b.lo 1b

    // Clear the level-2 table (all entries invalid).
    mov x10, #0
2:
    str xzr, [x21, x10, lsl #3]
    add x10, x10, #1
    cmp x10, #512
    b.lo 2b

    // slab PA = USER_PA_BASE + id * USER_SLAB_SIZE
    movz x9, #0x5000, lsl #16
    lsl x10, x19, #21                // id * 2 MB
    add x9, x9, x10
    movz x11, #USER_BLOCK_ATTR
    orr x9, x9, x11
    str x9, [x21]                    // L2 entry 0: the whole 2 MB slab

    // L1[USER_L1_INDEX] = L2 table descriptor.
    mov x10, #USER_L1_INDEX
    orr x9, x21, #USER_TABLE_ATTR
    str x9, [x20, x10, lsl #3]

    dsb ishst
    mov x0, x20
    b 10f
9:
    mov x0, #0
10:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size user_space_create, . - user_space_create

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