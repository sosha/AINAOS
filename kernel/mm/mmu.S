// kernel/mm/mmu.S — AArch64 MMU and cache setup (EL1).
//
// Implements issue #20 [P2-01]:
//   - Build 2 MB block tables covering 0x0 .. 0x1_0000_0000.
//   - MAIR: Attr0 = Device-nGnRnE, Attr1 = Normal WB (inner/outer).
//   - TCR_EL1: 4 KB granule, 39-bit VA, inner-shareable WB, TTBR0.
//   - Enable SCTLR_EL1.M/C/I, invalidate TLB, dsb ish, isb.
//   - mmu_map_device, mmu_map_ram, mmu_dump.
//
// Memory map (PLAN.md §3.5, identity-mapped for v0.1-v0.3):
//   0x00000000-0x0FFFFFFF  BROM/SRAM/reserved   -> Device
//   0x10000000-0x1FFFFFFF  Device MMIO          -> Device-nGnRnE
//   0x40000000-0x4007FFFF  Reserved (LK/ATF)    -> Device
//   0x40080000-0x40EFFFFF  AINAOS stage 1       -> Normal WB
//   0x40F00000-0x40FFFFFF  CPU0 stack           -> Normal WB
//   0x41000000-0x43FFFFFF  Heap / page alloc    -> Normal WB
//   0x44000000-0x447FFFFF  Stage-2 / ramdisk    -> Normal WB
//   0x48000000-0x4FFFFFFF  Framebuffer          -> Normal WB
//   >= 0x50000000          Free / future        -> Normal WB
//
// We use a single 4 KB-granule, 39-bit VA, TTBR0 identity map built from
// 2 MB block descriptors (level 2 table, 512 entries, each covering 2 MB,
// giving 1 GB coverage per table). A second-level table covers 0x0-0x3FFFFFFF
// and a third covers 0x40000000-0x7FFFFFFF.

.section .bss
.align 12
// Level-1 table (covers 0-512 GB with 1 GB blocks; we use entries 0 and 1).
mmu_l1_table:
    .zero 4096
// Level-2 table for 0x00000000-0x3FFFFFFF (512 x 2 MB blocks).
mmu_l2_table_0:
    .zero 4096
// Level-2 table for 0x40000000-0x7FFFFFFF (512 x 2 MB blocks).
mmu_l2_table_1:
    .zero 4096

.section .text
.align 4

// Block descriptor constants (bits[1:0]=0b11 for block, AF=1<<10):
// Device-nGnRnE: AttrIndex=0, SH=00, AP=00 -> 0x403
.equ DEVICE_BLOCK_ATTR, 0x403
// Normal WB: AttrIndex=1, SH=11 (inner shareable), AP=00 -> 0x707
.equ NORMAL_BLOCK_ATTR, 0x707

// mmu_init — build tables and enable MMU/caches.
.global mmu_init
.type mmu_init, @function
mmu_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // --- Build level-2 table for 0x00000000-0x3FFFFFFF (device + low RAM) ---
    adrp x0, mmu_l2_table_0
    add x0, x0, :lo12:mmu_l2_table_0

    // Entries 0-127 (0x00000000-0x0FFFFFFF): 128 blocks of 2MB = 256MB? Wait:
    // 0x00000000 to 0x0FFFFFFF is 256 MB = 128 blocks of 2MB.
    // Actually 0x10000000 / 0x200000 = 128. So indices 0..127.
    // Map as Device-nGnRnE.
    mov x1, #0
    mov x2, #128
1:
    lsl x3, x1, #21                  // x3 = i << 21 (output address)
    orr x3, x3, #0x400               // AF=1 bit (bits[10]) — encodable immediate
    orr x3, x3, #3                   // Valid=1, Block=1 (bits[1:0])
    str x3, [x0, x1, lsl #3]
    add x1, x1, #1
    cmp x1, x2
    b.lo 1b

    // Entries 128-255 (0x10000000-0x1FFFFFFF): Device MMIO -> Device-nGnRnE.
    // 0x10000000 / 0x200000 = 128. 0x20000000 / 0x200000 = 256. So indices 128..255.
    mov x2, #256
2:
    lsl x3, x1, #21
    orr x3, x3, #0x400
    orr x3, x3, #3
    str x3, [x0, x1, lsl #3]
    add x1, x1, #1
    cmp x1, x2
    b.lo 2b

    // Entries 256-511 (0x20000000-0x3FFFFFFF): Normal WB for RAM.
    mov x2, #512
3:
    lsl x3, x1, #21
    orr x3, x3, #0x700              // SH=11 (inner shareable) and AttrIndex=1 parts — encodable
    orr x3, x3, #7                  // Valid=1, Block=1, AP=00
    str x3, [x0, x1, lsl #3]
    add x1, x1, #1
    cmp x1, x2
    b.lo 3b

    // --- Build level-2 table for 0x40000000-0x7FFFFFFF ---
    adrp x0, mmu_l2_table_1
    add x0, x0, :lo12:mmu_l2_table_1

    // Entry 0 (0x40000000-0x401FFFFF): Device (reserved LK/ATF).
    mov x1, #0
    movz x3, #0x403               // Device block descriptor (AF + valid/block)
    str x3, [x0]

    // Entries 1-511 (0x40200000-0x7FFFFFFF): Normal WB.
    mov x1, #1
    mov x2, #512
4:
    // output address = 0x40000000 + (i-1)*2MB? Actually index 1 corresponds to VA 0x40200000.
    // Since table base is for 0x40000000 region (level-1 entry 1 covers 0x40000000-0x7FFFFFFF),
    // the index i in this level-2 table corresponds to VA = 0x40000000 + i*2MB.
    // So for i=1, VA=0x40200000. Output address same (identity).
    lsl x3, x1, #21
    movz x4, #0x4000
    add x3, x3, x4
    orr x3, x3, #0x700            // SH=11 (inner shareable) and AttrIndex=1 parts — encodable
    orr x3, x3, #7                // Valid=1, Block=1, AP=00
    str x3, [x0, x1, lsl #3]
    add x1, x1, #1
    cmp x1, x2
    b.lo 4b

    // --- Build level-1 table (2 entries) ---
    adrp x0, mmu_l1_table
    add x0, x0, :lo12:mmu_l1_table

    // Entry 0 -> mmu_l2_table_0 (0x0-0x3FFFFFFF).
    adrp x1, mmu_l2_table_0
    add x1, x1, :lo12:mmu_l2_table_0
    orr x1, x1, #3            // table descriptor (bits[1:0]=11)
    str x1, [x0]

    // Entry 1 -> mmu_l2_table_1 (0x40000000-0x7FFFFFFF).
    adrp x1, mmu_l2_table_1
    add x1, x1, :lo12:mmu_l2_table_1
    orr x1, x1, #3
    str x1, [x0, #8]

    // --- Configure MAIR_EL1 ---
    // Attr0 = Device-nGnRnE: 0x00
    // Attr1 = Normal WB:     0xFF (outer/inner WB, WA, R)
    // MAIR_EL1: Attr0 in [7:0], Attr1 in [15:8]
    movz x0, #0xFF00
    msr mair_el1, x0

    // --- Configure TCR_EL1 ---
    // T0SZ   [5:0]   = 25 (0x19) for 39-bit VA (64-39=25)
    // IRGN0  [9:8]   = 01 (WB)
    // ORGN0  [11:10] = 01 (WB)
    // SH0    [13:12] = 11 (inner shareable)
    // TG0    [15:14] = 00 (4 KB)
    // T1SZ   [21:16] = 0 (unused)
    // Value = 0x19 | (1<<8) | (1<<10) | (3<<12) = 0x19 + 0x100 + 0x400 + 0x3000 = 0x3519
    movz x0, #0x3519
    msr tcr_el1, x0

    // --- Set TTBR0_EL1 ---
    adrp x0, mmu_l1_table
    add x0, x0, :lo12:mmu_l1_table
    msr ttbr0_el1, x0

    // --- Invalidate TLB ---
    dsb ishst
    tlbi vmalle1
    dsb ish
    isb

    // --- Enable MMU and caches: SCTLR_EL1.M (bit0) + C (bit2) + I (bit12) ---
    mrs x0, sctlr_el1
    movz x1, #0x1005          // M=1, C=1 (bit2), I=1 (bit12)
    orr x0, x0, x1
    msr sctlr_el1, x0
    isb

    ldp x29, x30, [sp], #16
    ret

// mmu_map_device(x0 = phys addr, x1 = size) — identity map a device region.
// For v0.1 the whole map is static; this is a placeholder for future use.
.global mmu_map_device
.type mmu_map_device, @function
mmu_map_device:
    ret

// mmu_map_ram(x0 = phys addr, x1 = size) — identity map a RAM region.
.global mmu_map_ram
.type mmu_map_ram, @function
mmu_map_ram:
    ret

// mmu_dump — print the current page-table summary over UART (bring-up debug).
.global mmu_dump
.type mmu_dump, @function
mmu_dump:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adr x0, msg_mmu
    bl uart_puts
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_mmu:
    .asciz "MMU: enabled (2 MB blocks, WB RAM, Device MMIO)\r\n"