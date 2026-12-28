// hal/mmu_hal.S — AArch64 MMU and cache setup (EL1).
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
//
// ============================================================================
// Virtual Memory / Demand Paging extensions (Issue #178 [P1-11])
// ============================================================================
// 39-bit VA with 4KB granule = 3-level page table (L0, L1, L2, L3)
//   VA[47:39] = L0 index (9 bits, 512 GB per entry)
//   VA[38:30] = L1 index (9 bits, 1 GB per entry)
//   VA[29:21] = L2 index (9 bits, 2 MB per entry)
//   VA[20:12] = L3 index (9 bits, 4 KB per entry)
//   VA[11:0]  = page offset (12 bits)
//
// Page Table Descriptor (table entry pointing to next level):
//   bits[1:0]   = 0b11 (Table)
//   bits[2]     = 0 (ignored)
//   bits[5:4]   = AP[2:1] (00 = EL1 RW, EL0 none)
//   bits[7:6]   = SH (11 = inner shareable)
//   bit[8]      = AF (Access Flag)
//   bit[9]      = nG (not global)
//   bit[10]     = reserved (0)
//   bit[11]     = PXN (Privileged Execute Never)
//   bits[47:12] = next table PA[47:12]
//
// Page Descriptor (L3 - 4KB page):
//   bits[1:0]   = 0b11 (Page)
//   bits[2]     = AttrIndx (1 = Normal WB)
//   bits[5:4]   = AP[2:1] (01 = EL0/EL1 RW, 00 = EL1 RW only)
//   bits[7:6]   = SH (11 = inner shareable)
//   bit[8]      = AF (Access Flag)
//   bit[9]      = nG (not global)
//   bit[10]     = reserved (0)
//   bit[11]     = reserved (0)
//   bit[12]     = UXN (User Execute Never)
//   bit[13]     = PXN (Privileged Execute Never)
//   bit[47:16]  = page PA[47:16]
//   bit[51]     = DBM (Dirty Bit Modifier) - ARMv8.1+
//   bit[54:52]  = reserved
//   bit[55]     = PXNTable
//   bit[56]     = XNTable
//   bit[57]     = APTable
//   bit[58]     = NSTable
//   bit[59]     = reserved
//   bit[60]     = GP (Guarded Page) - ARMv8.5+
//   bit[61]     = reserved
//   bit[62]     = Contiguous
//   bit[63]     = PXNTable (upper)

.equ DEVICE_BLOCK_ATTR,  0x401
.equ NORMAL_BLOCK_ATTR,  0x705

// ---- Virtual Memory / Demand Paging constants (#178) -------------------
// Page table descriptor types
.equ PTE_TYPE_INVALID,   0x0
.equ PTE_TYPE_TABLE,     0x3
.equ PTE_TYPE_BLOCK,     0x1
.equ PTE_TYPE_PAGE,      0x3

// Table descriptor attributes (L0/L1/L2 pointing to next level table)
// AP=00 (EL1 RW, EL0 none), SH=inner, AF=1, nG=1, PXN=1
.equ TABLE_DESC_ATTR,    0x1C3 // bits[1:0]=11(Table) bits[7:6]=11(Inner) bit8=AF bit9=nG

// Page descriptor attributes for user pages (EL0/EL1 RW)
// AttrIdx=1 (Normal WB), AP=01 (EL0/EL1 RW), SH=inner, AF=1, nG=1, UXN=1, PXN=1, DBM=1
.equ USER_PAGE_ATTR,     0x0000000000000F47  // Page | AttrIdx1 | AP=01 | SH=inner | AF | nG

// Page descriptor attributes for kernel pages (EL1 RW only, executable)
// AttrIdx=1, AP=00, SH=inner, AF=1, nG=0, PXN=0, DBM=1
.equ KERNEL_PAGE_ATTR,   0x0000000000000713  // Page | AttrIdx1 | AP=00 | SH=inner | AF | DBM

// Page descriptor for device memory (EL1 only)
// AttrIdx=0 (Device), AP=00, SH=inner, AF=1, nG=1, PXN=1, UXN=1
.equ DEVICE_PAGE_ATTR,   0x0000000000000413  // Page | AttrIdx0 | AP=00 | SH=inner | AF | nG | PXN | UXN

// Page flags (stored in software page frame metadata)
.equ PG_PRESENT,         0x01   // Page is resident in physical memory
.equ PG_ACCESSED,        0x02   // Page has been accessed (hardware AF)
.equ PG_DIRTY,           0x04   // Page has been written (hardware DBM)
.equ PG_SWAPPED,         0x08   // Page is swapped out to swap file
.equ PG_FILE_BACKED,     0x10   // Page backed by a file (mmap)
.equ PG_LOCKED,          0x20   // Page locked in memory (mlock)

// ASID support
.equ TCR_ASID_ENABLE,    0x0000000000400000  // TCR_EL1.A1 = 1 (bit 22)
.equ ASID_KERNEL,        0x00
.equ ASID_SHIFT,         48

// User VA space layout (39-bit VA, TTBR0)
// Kernel identity: 0x0000_0000_0000_0000 - 0x0000_003F_FFFF_FFFF (512 GB, 1GB blocks)
// User space:      0x0000_0040_0000_0000 - 0x0000_007F_FFFF_FFFF (512 GB, demand paged)

.equ USER_MMAP_BASE,     0x0000004040000000  // Start of mmap region (64 GB offset)
.equ USER_MMAP_END,      0x0000008000000000  // End of user space (512 GB)

// Page table levels for 39-bit VA, 4KB granule
.equ PT_L0_SHIFT,        39
.equ PT_L1_SHIFT,        30
.equ PT_L2_SHIFT,        21
.equ PT_L3_SHIFT,        12
.equ PT_INDEX_MASK,      0x1FF  // 9 bits per level

// Maximum page table pages per task (L0=1, L1=512, L2=512*512, but sparse allocation)
.equ MAX_PT_PAGES_PER_TASK, 64  // Conservative limit for L1/L2/L3 tables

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
.equ USER_FB_VA,     0x0000004010000000
.equ USER_BIG_VA,    0x0000004020000000
.equ USER_SHM_VA,    0x0000004030000000
.equ USER_L1_INDEX,  256
.equ USER_SLAB_SIZE, 0x200000
.equ USER_PA_BASE,   0x50000000
.equ USER_BIG_PA,    0x51000000
.equ USER_SHM_PA,    0x58000000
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

// ============================================================================
// Virtual Memory / Demand Paging BSS (#178)
// ============================================================================

// Per-task L0 table (level 0, 512 entries = 4KB each)
// Each task gets its own L0 table for full 39-bit VA space isolation
.align 12
user_l0_pool:
    .zero 4096 * USER_MAX_TASKS

// Per-task L1 table pool (allocated on demand)
// Max 64 L1 tables per task = 256 KB per task
.align 12
user_l1_pt_pool:
    .zero 4096 * MAX_PT_PAGES_PER_TASK * USER_MAX_TASKS

// Per-task L2 table pool (allocated on demand)  
.align 12
user_l2_pt_pool:
    .zero 4096 * MAX_PT_PAGES_PER_TASK * USER_MAX_TASKS

// Per-task L3 table pool (page tables, allocated on demand)
.align 12
user_l3_pt_pool:
    .zero 4096 * MAX_PT_PAGES_PER_TASK * USER_MAX_TASKS

// Per-task page table allocation bitmaps (1 bit per 4KB table page)
// 64 tables max = 64 bits = 8 bytes per task per level
.balign 8
user_l1_pt_bitmap:
    .zero 8 * USER_MAX_TASKS
.balign 8
user_l2_pt_bitmap:
    .zero 8 * USER_MAX_TASKS
.balign 8
user_l3_pt_bitmap:
    .zero 8 * USER_MAX_TASKS

// Per-task upper VA bounds for extra mapped windows (0 = not mapped).
.balign 8
.global user_task_fb_end
user_task_fb_end:
    .zero 8 * USER_MAX_TASKS
.global user_task_big_end
user_task_big_end:
    .zero 8 * USER_MAX_TASKS
.global user_task_shm_end
user_task_shm_end:
    .zero 8 * USER_MAX_TASKS
// Buddy-allocated PA backing each task's private >2MB window (#168).
.global user_task_big_pa
user_task_big_pa:
    .zero 8 * USER_MAX_TASKS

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

    // TCR_EL1: T0SZ=25 (39-bit VA), IRGN0=WB, ORGN0=WB, SH0=inner, TG0=4K,
    // A1=1 (bit 22: ASID from TTBR0_EL1[55:48]).
    movz x0, #0x3519
    movk x0, #(TCR_ASID_ENABLE >> 16), lsl #16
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

    // Clear per-task optional window bounds (FB / BIG / SHM).
    adrp x9, user_task_fb_end
    add x9, x9, :lo12:user_task_fb_end
    str xzr, [x9, x19, lsl #3]
    adrp x9, user_task_big_end
    add x9, x9, :lo12:user_task_big_end
    str xzr, [x9, x19, lsl #3]
    adrp x9, user_task_shm_end
    add x9, x9, :lo12:user_task_shm_end
    str xzr, [x9, x19, lsl #3]

    dsb ishst
    tlbi vmalle1
    dsb ish
    isb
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

// user_map_fb(x0 = task_id) -> x0 = USER_FB_VA + offset, or 0 if no FB.
// Maps g_fb_base..(height*stride) into task's L2[128..143] as EL0/EL1 RW Normal WB.
.global user_map_fb
.type user_map_fb, @function
user_map_fb:
    cmp x0, #USER_MAX_TASKS
    b.hs 9f
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x1, [x9]                     // x1 = fb_base PA
    cbz x1, 9f
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w2, [x9]
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w3, [x9]
    mul x2, x2, x3
    cbz x2, 9f

    mov x9, #0x200000
    sub x9, x9, #1
    and x10, x1, x9                  // x10 = fb offset inside 2 MB block
    bic x11, x1, x9                  // x11 = aligned start PA
    add x12, x1, x2                  // end PA
    add x12, x12, x9
    bic x12, x12, x9                 // aligned end PA
    sub x12, x12, x11
    lsr x12, x12, #21                // nblocks
    cbz x12, 9f
    cmp x12, #16
    b.ls 1f
    mov x12, #16                     // cap at 32 MB
1:
    lsl x13, x0, #12
    adrp x14, user_l2_pool
    add x14, x14, :lo12:user_l2_pool
    add x14, x14, x13                // L2 base
    movz x15, #USER_BLOCK_ATTR
    mov x4, #0
2:
    add x5, x4, #128                 // L2[128 + k]
    lsl x6, x4, #21
    add x6, x11, x6
    orr x6, x6, x15
    str x6, [x14, x5, lsl #3]
    add x4, x4, #1
    cmp x4, x12
    b.lo 2b

    // Record mapped upper VA in user_task_fb_end[task_id]
    movz x4, #0x40, lsl #32
    movk x4, #0x1000, lsl #16        // USER_FB_VA
    lsl x5, x12, #21
    add x5, x4, x5
    adrp x6, user_task_fb_end
    add x6, x6, :lo12:user_task_fb_end
    str x5, [x6, x0, lsl #3]

    dsb ishst
    tlbi vmalle1
    dsb ish
    isb
    add x0, x4, x10                  // USER_FB_VA + offset
    ret
9:
    mov x0, #0
    ret
.size user_map_fb, . - user_map_fb

// user_map_fb_surface(x0 = task_id, x1 = pa, x2 = size_bytes)
//   -> x0 = USER_FB_VA + offset, or 0. Windowed-app variant of
// user_map_fb (#56): maps an arbitrary offscreen surface [pa, pa+size)
// into the task's L2[128..143] instead of the shared framebuffer, so an
// EL0 windowed app draws into its own surface and the kernel composites
// it on SYS_FB_FLUSH (see kernel/win.S). Same return/end-record contract.
.global user_map_fb_surface
.type user_map_fb_surface, @function
user_map_fb_surface:
    cmp x0, #USER_MAX_TASKS
    b.hs 9f
    cbz x1, 9f
    cbz x2, 9f
    mov x16, x1                          // x16 = pa
    mov x17, x2                          // x17 = size

    mov x9, #0x200000
    sub x9, x9, #1
    and x10, x16, x9                     // x10 = offset inside 2 MB block
    bic x11, x16, x9                     // x11 = aligned start PA
    add x12, x16, x17                    // end PA
    add x12, x12, x9
    bic x12, x12, x9                     // aligned end PA
    sub x12, x12, x11
    lsr x12, x12, #21                    // nblocks
    cbz x12, 9f
    cmp x12, #16
    b.ls 1f
    mov x12, #16                         // cap at 32 MB
1:
    lsl x13, x0, #12
    adrp x14, user_l2_pool
    add x14, x14, :lo12:user_l2_pool
    add x14, x14, x13                    // L2 base
    movz x15, #USER_BLOCK_ATTR
    mov x4, #0
2:
    add x5, x4, #128                     // L2[128 + k]
    lsl x6, x4, #21
    add x6, x11, x6
    orr x6, x6, x15
    str x6, [x14, x5, lsl #3]
    add x4, x4, #1
    cmp x4, x12
    b.lo 2b

    movz x4, #0x40, lsl #32
    movk x4, #0x1000, lsl #16            // USER_FB_VA
    lsl x5, x12, #21
    add x5, x4, x5
    adrp x6, user_task_fb_end
    add x6, x6, :lo12:user_task_fb_end
    str x5, [x6, x0, lsl #3]

    dsb ishst
    tlbi vmalle1
    dsb ish
    isb
    add x0, x4, x10                      // USER_FB_VA + offset
    ret
9:
    mov x0, #0
    ret
.size user_map_fb_surface, . - user_map_fb_surface

// user_map_shm(x0 = task_id, x1 = region_id, x2 = size_bytes) -> x0 = VA or 0.
//   region_id 0: private >2MB slab (up to 16 MB) at USER_BIG_VA (0x4020000000)
//   region_id 1: shared 16 MB IPC/weights window at USER_SHM_VA (0x4030000000)
.global user_map_shm
.type user_map_shm, @function
user_map_shm:
    cbz x0, 9f
    cmp x0, #USER_MAX_TASKS
    b.hs 9f
    cbz x2, 9f
    cbz x3, 9f
    mov x16, x2                       // pa
    mov x9, #0x200000
    sub x10, x9, #1
    tst x16, x10
    b.ne 9f                           // pa must be 2 MB aligned
    add x11, x3, x10
    lsr x11, x11, #21                 // nblocks (2 MB each)
    cbz x11, 9f
    cmp x11, #8
    b.ls 1f
    mov x11, #8                       // cap at 16 MB (8 * 2 MB)
1:
    cbz x1, map_big
    cmp x1, #1
    b.ne 9f

    // region 1: shared 16 MB window at VA USER_SHM_VA (L2[384..391])
    movz x5, #0x40, lsl #32
    movk x5, #0x3000, lsl #16        // USER_SHM_VA
    mov x6, #384                      // L2 base index
    adrp x7, user_task_shm_end
    add x7, x7, :lo12:user_task_shm_end
    b map_common

map_big:
    // region 0: per-task private slab at VA USER_BIG_VA (L2[256..263])
    movz x5, #0x40, lsl #32
    movk x5, #0x2000, lsl #16        // USER_BIG_VA
    mov x6, #256                      // L2 base index
    adrp x7, user_task_big_end
    add x7, x7, :lo12:user_task_big_end
    adrp x8, user_task_big_pa
    add x8, x8, :lo12:user_task_big_pa
    str x16, [x8, x0, lsl #3]         // record owned buddy block

map_common:
    lsl x9, x0, #12
    adrp x10, user_l2_pool
    add x10, x10, :lo12:user_l2_pool
    add x10, x10, x9                  // L2 table base
    movz x12, #USER_BLOCK_ATTR
    mov x13, #0
2:
    add x14, x6, x13
    lsl x15, x13, #21
    add x15, x16, x15
    orr x15, x15, x12
    str x15, [x10, x14, lsl #3]
    add x13, x13, #1
    cmp x13, x11
    b.lo 2b

    lsl x11, x11, #21
    add x11, x5, x11
    str x11, [x7, x0, lsl #3]         // per-task upper VA bound

    dsb ishst
    tlbi vmalle1
    dsb ish
    isb
    mov x0, x5
    ret
9:
    mov x0, #0
    ret
.size user_map_shm, . - user_map_shm

// user_unmap_big(x0 = task_id) — free a task's buddy-backed private slab,
// clear its user_task_big_pa/end records and invalidate its L2 window.
// Called from task_exit and before remapping region 0 (#168).
.global user_unmap_big
.type user_unmap_big, @function
user_unmap_big:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    cbz x19, 9f
    cmp x19, #USER_MAX_TASKS
    b.hs 9f
    adrp x9, user_task_big_pa
    add x9, x9, :lo12:user_task_big_pa
    add x9, x9, x19, lsl #3
    ldr x0, [x9]
    cbz x0, 9f
    str xzr, [x9]
    adrp x10, user_task_big_end
    add x10, x10, :lo12:user_task_big_end
    str xzr, [x10, x19, lsl #3]
    lsl x11, x19, #12
    adrp x12, user_l2_pool
    add x12, x12, :lo12:user_l2_pool
    add x12, x12, x11
    mov x13, #0
    mov x14, #256
1:
    add x15, x14, x13
    str xzr, [x12, x15, lsl #3]
    add x13, x13, #1
    cmp x13, #8
    b.lo 1b
    dsb ishst
    tlbi vmalle1
    dsb ish
    isb
    bl buddy_free                    // x0 still holds the recorded PA
9:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size user_unmap_big, . - user_unmap_big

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


// ============================================================================
// Virtual Memory / Demand Paging Functions (#178)
// ============================================================================

// pt_alloc_table(x0 = task_id, x1 = level) -> x0 = table PA, or 0 on failure
// level: 1 = L1, 2 = L2, 3 = L3
// Allocates a 4KB page table from the per-task pool for the given level.
.global pt_alloc_table
.type pt_alloc_table, @function
pt_alloc_table:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0          // task_id
    mov x20, x1          // level

    cbz x19, pt_alloc_fail
    cmp x19, #USER_MAX_TASKS
    b.hs pt_alloc_fail
    cbz x20, pt_alloc_fail
    cmp x20, #3
    b.hi pt_alloc_fail

    // Select pool and bitmap based on level
    cmp x20, #1
    b.eq pt_alloc_l1
    cmp x20, #2
    b.eq pt_alloc_l2
    // level 3
    b pt_alloc_l3

pt_alloc_l1:
    adrp x21, user_l1_pt_pool
    add x21, x21, :lo12:user_l1_pt_pool
    adrp x22, user_l1_pt_bitmap
    add x22, x22, :lo12:user_l1_pt_bitmap
    b pt_alloc_common

pt_alloc_l2:
    adrp x21, user_l2_pt_pool
    add x21, x21, :lo12:user_l2_pt_pool
    adrp x22, user_l2_pt_bitmap
    add x22, x22, :lo12:user_l2_pt_bitmap
    b pt_alloc_common

pt_alloc_l3:
    adrp x21, user_l3_pt_pool
    add x21, x21, :lo12:user_l3_pt_pool
    adrp x22, user_l3_pt_bitmap
    add x22, x22, :lo12:user_l3_pt_bitmap

pt_alloc_common:
    // x21 = pool base, x22 = bitmap base
    // Each task has 8 bytes (64 bits) of bitmap
    lsl x9, x19, #3      // task_id * 8
    add x22, x22, x9     // bitmap for this task

    // Find first zero bit in 64-bit bitmap
    ldr x10, [x22]
    mov x11, #0          // bit index
pt_find_bit:
    cmp x11, #64
    b.hs pt_alloc_fail   // all 64 tables in use
    tst x10, #1
    b.eq pt_bit_found
    lsr x10, x10, #1
    add x11, x11, #1
    b pt_find_bit

pt_bit_found:
    // Mark bit as used
    mov x12, #1
    lsl x12, x12, x11
    orr x10, x10, x12
    str x10, [x22]

    // Calculate table address
    lsl x13, x11, #12    // index * 4KB
    add x0, x21, x13
    add x0, x0, x19, lsl #12  // task_id * 4096 * MAX_PT_PAGES_PER_TASK (handled by pool layout)
    // Actually, pool is [MAX_PT_PAGES_PER_TASK * USER_MAX_TASKS] tables
    // Each task gets a contiguous block of MAX_PT_PAGES_PER_TASK tables
    lsl x14, x19, #6     // task_id * 64
    add x14, x14, x11    // table index within task's allocation
    lsl x14, x14, #12    // * 4KB
    add x0, x21, x14

    // Clear the table
    mov x15, #0
pt_clear_loop:
    cmp x15, #512
    b.hs pt_alloc_done
    str xzr, [x0, x15, lsl #3]
    add x15, x15, #1
    b pt_clear_loop

pt_alloc_done:
    dsb ishst
    b pt_alloc_ret

pt_alloc_fail:
    mov x0, #0

pt_alloc_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size pt_alloc_table, . - pt_alloc_table


// pt_free_table(x0 = task_id, x1 = level, x2 = table PA)
// Returns table to the pool.
.global pt_free_table
.type pt_free_table, @function
pt_free_table:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0          // task_id
    mov x20, x1          // level
    mov x21, x2          // table PA

    cbz x19, pt_free_ret
    cmp x19, #USER_MAX_TASKS
    b.hs pt_free_ret
    cbz x20, pt_free_ret
    cmp x20, #3
    b.hi pt_free_ret
    cbz x21, pt_free_ret

    // Select bitmap based on level
    cmp x20, #1
    b.eq pt_free_l1
    cmp x20, #2
    b.eq pt_free_l2
    // level 3
    b pt_free_l3

pt_free_l1:
    adrp x22, user_l1_pt_pool
    add x22, x22, :lo12:user_l1_pt_pool
    adrp x23, user_l1_pt_bitmap
    add x23, x23, :lo12:user_l1_pt_bitmap
    b pt_free_common

pt_free_l2:
    adrp x22, user_l2_pt_pool
    add x22, x22, :lo12:user_l2_pt_pool
    adrp x23, user_l2_pt_bitmap
    add x23, x23, :lo12:user_l2_pt_bitmap
    b pt_free_common

pt_free_l3:
    adrp x22, user_l3_pt_pool
    add x22, x22, :lo12:user_l3_pt_pool
    adrp x23, user_l3_pt_bitmap
    add x23, x23, :lo12:user_l3_pt_bitmap

pt_free_common:
    // Calculate table index within task's allocation
    sub x21, x21, x22
    lsr x21, x21, #12    // table index (0..MAX_PT_PAGES_PER_TASK*USER_MAX_TASKS-1)
    lsr x9, x21, #6      // task_id
    and x10, x21, #0x3F  // index within task (0..63)
    cmp x9, x19
    b.ne pt_free_ret     // not our table

    // Clear bit in bitmap
    lsl x9, x19, #3
    add x23, x23, x9
    ldr x11, [x23]
    mov x12, #1
    lsl x12, x12, x10
    mvn x12, x12
    and x11, x11, x12
    str x11, [x23]

pt_free_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size pt_free_table, . - pt_free_table


// page_table_walk(x0 = task_id, x1 = VA, x2 = create_flags) -> x0 = L3 entry ptr or 0
// create_flags: bit 0 = create L1 if missing, bit 1 = create L2 if missing, bit 2 = create L3 if missing
// Returns pointer to L3 page table entry for the VA, or 0 if not present and not created.
.global page_table_walk
.type page_table_walk, @function
page_table_walk:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0          // task_id
    mov x20, x1          // VA
    mov x21, x2          // create_flags

    cbz x19, pt_walk_fail
    cmp x19, #USER_MAX_TASKS
    b.hs pt_walk_fail

    // Active tasks use a cloned L1 root. Walk L1 -> L2 -> L3.
    lsl x9, x19, #12
    adrp x10, user_l1_pool
    add x10, x10, :lo12:user_l1_pool
    add x22, x10, x9
    lsr x23, x20, #PT_L1_SHIFT
    and x23, x23, #PT_INDEX_MASK
    ldr x24, [x22, x23, lsl #3]
    cbz x24, pt_walk_l1_missing
    and x9, x24, #3
    cmp x9, #PTE_TYPE_BLOCK
    b.ne pt_walk_l1_table
    // Split only the high user mmap range; preserve all fixed identity blocks.
    movz x9, #0x4000, lsl #16
    movk x9, #0x0040, lsl #32
    cmp x20, x9
    b.lo pt_walk_fail
    tst x21, #7
    beq pt_walk_fail
    mov x0, x19
    mov x1, #2
    bl pt_alloc_table
    cbz x0, pt_walk_fail
    movz x25, #USER_TABLE_ATTR
    orr x24, x0, x25
    str x24, [x22, x23, lsl #3]
pt_walk_l1_table:
    and x9, x24, #3
    cmp x9, #PTE_TYPE_TABLE
    b.ne pt_walk_fail
    lsr x22, x24, #12
    lsl x22, x22, #12

    // ---- L2 index ----
    lsr x23, x20, #PT_L2_SHIFT
    and x23, x23, #PT_INDEX_MASK
    ldr x24, [x22, x23, lsl #3]
    cbz x24, pt_walk_l2_missing
    and x9, x24, #3
    cmp x9, #PTE_TYPE_TABLE
    b.ne pt_walk_fail
    lsr x22, x24, #12
    lsl x22, x22, #12

    // ---- L3 index ----
    lsr x23, x20, #PT_L3_SHIFT
    and x23, x23, #PT_INDEX_MASK
    add x0, x22, x23, lsl #3
    b pt_walk_ret

// ---- L1 missing ----
pt_walk_l1_missing:
    tst x21, #1
    beq pt_walk_fail
    mov x0, x19
    mov x1, #2
    bl pt_alloc_table
    cbz x0, pt_walk_fail
    movz x25, #USER_TABLE_ATTR
    orr  x24, x0, x25
    str  x24, [x22, x23, lsl #3]
    b pt_walk_l1_table

// ---- L2 missing ----
pt_walk_l2_missing:
    tst x21, #4
    beq pt_walk_fail
    mov x0, x19
    mov x1, #3
    bl pt_alloc_table
    cbz x0, pt_walk_fail
    movz x25, #USER_TABLE_ATTR
    orr  x24, x0, x25
    str  x24, [x22, x23, lsl #3]
    lsr x22, x24, #12
    lsl x22, x22, #12
    lsr x23, x20, #PT_L3_SHIFT
    and x23, x23, #PT_INDEX_MASK
    add x0, x22, x23, lsl #3
    b pt_walk_ret

pt_walk_fail:
    mov x0, #0

pt_walk_ret:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size page_table_walk, . - page_table_walk


// user_map_page(x0 = task_id, x1 = VA, x2 = PA, x3 = flags) -> x0 = 0 on success, -1 on failure
// flags: bit 0 = USER (EL0 access), bit 1 = RO (read-only), bit 2 = EXEC (executable)
// Maps a single 4KB page in the task's page tables.
.global user_map_page
.type user_map_page, @function
user_map_page:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0          // task_id
    mov x20, x1          // VA
    mov x21, x2          // PA
    mov x22, x3          // flags

    cbz x19, umap_fail
    cmp x19, #USER_MAX_TASKS
    b.hs umap_fail
    cbz x20, umap_fail
    cbz x21, umap_fail

    // Align VA and PA to 4KB
    and x20, x20, #~0xFFF
    and x21, x21, #~0xFFF

    // Build page descriptor
    mov x9, #USER_PAGE_ATTR
    tst x22, #1          // USER flag
    b.ne umap_user
    // Kernel page
    mov x9, #KERNEL_PAGE_ATTR
umap_user:
    tst x22, #2          // RO flag
    beq umap_rw
    // Read-only: AP=10 (EL1 RO, EL0 RO) -> but we use AP=01 for user, AP=00 for kernel
    // For user RO: AP=11 (EL1 RO, EL0 RO) - but ARM only has AP[2:1]
    // AP=10 = EL1 RO, EL0 none; AP=11 = EL1 RO, EL0 RO
    // Modify bits 5:4 from 01 to 11
    and x9, x9, #~(0x3 << 4)
    orr x9, x9, #(0x3 << 4)
umap_rw:
    tst x22, #4          // EXEC flag
    beq umap_noexec
    // Executable: clear UXN (bit 12) and PXN (bit 13)
    bic x9, x9, #(0x3 << 12)
umap_noexec:
    orr x9, x9, x21      // add PA
    mov x22, x9          // keep descriptor across the page-table walk
    // Walk page tables, creating intermediate tables
    mov x0, x19
    mov x1, x20
    mov x2, #7           // create L1, L2, L3
    bl page_table_walk
    cbz x0, umap_fail
    // x0 = L3 entry pointer
    str x22, [x0]
    dsb ishst
    // Invalidate TLB for this VA (ASID-tagged)
    mov x10, x19
    lsl x10, x10, #ASID_SHIFT
    orr x10, x10, x20
    tlbi vaae1is, x10
    dsb ish
    isb
    mov x0, #0
    b umap_ret

umap_fail:
    mov x0, #-1

umap_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size user_map_page, . - user_map_page


// user_unmap_page(x0 = task_id, x1 = VA) -> x0 = 0 on success, -1 on failure
// Unmaps a single 4KB page. Does not free the physical page (caller must handle).
.global user_unmap_page
.type user_unmap_page, @function
user_unmap_page:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0          // task_id
    mov x20, x1          // VA

    cbz x19, unmap_fail
    cmp x19, #USER_MAX_TASKS
    b.hs unmap_fail
    cbz x20, unmap_fail

    and x20, x20, #~0xFFF

    // Walk page tables (no create)
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl page_table_walk
    cbz x0, unmap_fail
    // x0 = L3 entry pointer
    str xzr, [x0]
    dsb ishst
    // Invalidate TLB
    mov x10, x19
    lsl x10, x10, #ASID_SHIFT
    orr x10, x10, x20
    tlbi vaae1is, x10
    dsb ish
    isb
    mov x0, #0
    b unmap_ret

unmap_fail:
    mov x0, #-1

unmap_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size user_unmap_page, . - user_unmap_page


// user_space_create_vm(x0 = task_id) -> x0 = L0 table base (with ASID in TTBR0)
// Extended version of user_space_create that sets up full 3-level page tables with ASID.
.global user_space_create_vm
.type user_space_create_vm, @function
user_space_create_vm:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0          // task_id

    cmp x19, #USER_MAX_TASKS
    b.hs usvm_fail

    // Allocate L0 table for this task
    lsl x9, x19, #12
    adrp x20, user_l0_pool
    add x20, x20, :lo12:user_l0_pool
    add x20, x20, x9     // x20 = this task's L0 table

    // Clone the kernel L1 table entries into L0[0] (kernel space 0-512GB)
    // Kernel uses 1GB blocks at L1 level. We need to replicate at L0 level.
    // For 39-bit VA, kernel space is 0x0000_0000_0000_0000 - 0x0000_003F_FFFF_FFFF
    // L0 index 0 covers 0-512GB. We need to point to a table that has the 1GB blocks.
    // Simpler: allocate L1 table and copy kernel L1 entries there.
    
    // Allocate L1 table for kernel space
    mov x0, x19
    mov x1, #1
    bl pt_alloc_table
    cbz x0, usvm_fail
    mov x21, x0          // L1 table PA

    // Copy kernel L1 table (512 entries of 1GB blocks)
    adrp x22, mmu_l1_table
    add x22, x22, :lo12:mmu_l1_table
    mov x23, #0
1:
    ldr x24, [x22, x23, lsl #3]
    str x24, [x21, x23, lsl #3]
    add x23, x23, #1
    cmp x23, #512
    b.lo 1b

    // Point L0[0] to this L1 table
    movz x25, #0x1C3
    orr  x24, x21, x25
    str  x24, [x20]       // L0[0] = kernel L1 table

    // Clear other L0 entries (user space starts at L0 index 1 = 512GB)
    mov x23, #1
2:
    cmp x23, #512
    b.hs 3f
    str xzr, [x20, x23, lsl #3]
    add x23, x23, #1
    b 2b

3:
    // Now set up user space at L0 index 1 (0x4000000000 >> 39 = 1? No...)
    // VA 0x0000_0040_0000_0000 >> 39 = 0x20 = 32
    // Actually 39-bit VA: top bit is 38. 0x4000000000 >> 39 = 0. So L0 index 0.
    // But kernel uses L0 index 0 for 0-512GB. User space is within that.
    // So user space L1 index = 0x4000000000 >> 30 = 256.
    // We already have L0[0] pointing to kernel L1 table. Need to replace L1[256] with user L2.
    
    // Allocate L2 table for user slab
    mov x0, x19
    mov x1, #2
    bl pt_alloc_table
    cbz x0, usvm_fail
    mov x22, x0          // L2 table PA

    // Clear L2 table
    mov x23, #0
4:
    cmp x23, #512
    b.hs 5f
    str xzr, [x22, x23, lsl #3]
    add x23, x23, #1
    b 4b

5:
    // Map 2MB slab at L2[0] (VA 0x4000000000 + 0 = 0x4000000000)
    movz x23, #0x5000, lsl #16
    lsl x24, x19, #21
    add x23, x23, x24    // PA = USER_PA_BASE + id*2MB
    movz x24, #USER_BLOCK_ATTR
    orr x23, x23, x24
    str x23, [x22]       // L2[0] = 2MB block

    // Update kernel L1[256] to point to this L2 table
    movz x25, #0x1C3
    orr  x23, x22, x25
    str  x23, [x21, #2048]  // L1[256] = L2 table descriptor

    // Clear per-task optional window bounds
    adrp x23, user_task_fb_end
    add x23, x23, :lo12:user_task_fb_end
    str xzr, [x23, x19, lsl #3]
    adrp x23, user_task_big_end
    add x23, x23, :lo12:user_task_big_end
    str xzr, [x23, x19, lsl #3]
    adrp x23, user_task_shm_end
    add x23, x23, :lo12:user_task_shm_end
    str xzr, [x23, x19, lsl #3]

    // Build TTBR0 with ASID
    // ASID = task_id (1-7), ASID_KERNEL = 0
    mov x23, x19
    lsl x23, x23, #ASID_SHIFT
    orr x20, x20, x23    // TTBR0 = L0 table | ASID

    dsb ishst
    tlbi vmalle1
    dsb ish
    isb
    mov x0, x20
    b usvm_ret

usvm_fail:
    mov x0, #0

usvm_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size user_space_create_vm, . - user_space_create_vm


// user_get_pt_base(x0 = task_id) -> x0 = L0 table PA (for TTBR0)
.global user_get_pt_base
.type user_get_pt_base, @function
user_get_pt_base:
    cbz x0, 9f
    cmp x0, #USER_MAX_TASKS
    b.hs 9f
    lsl x1, x0, #12
    adrp x2, user_l0_pool
    add x2, x2, :lo12:user_l0_pool
    add x0, x2, x1
    ret
9:
    mov x0, #0
    ret
.size user_get_pt_base, . - user_get_pt_base


.include "include/board_desc.inc"

// mmu_board_shm_pa() -> x0 = shared IPC/weights window PA from g_board_desc
.global mmu_board_shm_pa
.type mmu_board_shm_pa, @function
mmu_board_shm_pa:
    adrp x9, g_board_desc
    add x9, x9, :lo12:g_board_desc
    ldr x0, [x9, #BD_OFF_SHM_BASE_U64]
    cbnz x0, 1f
    movz x0, #0x5800, lsl #16        // fallback USER_SHM_PA
1:
    ret
.size mmu_board_shm_pa, . - mmu_board_shm_pa

// mmu_board_model_arena(x0 = out_base_u64, x1 = out_size_u64) -> w0 = 0 or -19
.global mmu_board_model_arena
.type mmu_board_model_arena, @function
mmu_board_model_arena:
    adrp x9, g_board_desc
    add x9, x9, :lo12:g_board_desc
    ldr x10, [x9, #BD_OFF_MODEL_ARENA_BASE_U64]
    ldr x11, [x9, #BD_OFF_MODEL_ARENA_SIZE_U64]
    cbz x10, 1f
    cbz x11, 1f
    cbz x0, 2f
    str x10, [x0]
2:
    cbz x1, 3f
    str x11, [x1]
3:
    mov w0, #0
    ret
1:
    mov w0, #-19
    ret
.size mmu_board_model_arena, . - mmu_board_model_arena

.section .rodata
msg_mmu:
    .asciz "MMU: enabled (1GB blocks, Normal WB RAM, Device MMIO)\r\n"
