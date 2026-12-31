// kernel/el0.S — EL0 synchronous-exception entry, demand-paging page_in(),
// clock-hand eviction page_out(), rewritten el0_fault, and EL0 self-test setup.
// Issue #51 [P6-01] / #178.

// Vector slot 8 (synchronous exception from a lower EL, AArch64) points here.
// The hardware has already banked the user context in ELR_EL1/SPSR_EL1/SP_EL0
// and entered EL1h on SP_EL1, which is the running task's kernel stack.

// User register frame (F_* offsets, 288 bytes, 16-byte aligned):
// +0   x0..x29 (pairs)     +240 x30
// +248 ELR_EL1             +256 SPSR_EL1
// +264 SP_EL0              +272 ESR_EL1
.equ F_X0,   0
.equ F_X1,   8
.equ F_X30,  240
.equ F_ELR,  248
.equ F_SPSR, 256
.equ F_SP0,  264
.equ F_ESR,  272
.equ F_SIZE, 288

// ASID constants (TTBR0_EL1[55:48] with TCR_EL1.A1 = 1)
.equ ASID_SHIFT,  48
.equ ASID_MASK,   0xFF
.equ ASID_KERNEL, 0x00

// Page table walk constants (39-bit VA, 4 KiB granule)
.equ PT_L0_SHIFT,   39
.equ PT_L1_SHIFT,   30
.equ PT_L2_SHIFT,   21
.equ PT_L3_SHIFT,   12
.equ PT_INDEX_MASK, 0x1FF
.equ PT_ADDR_MASK,  0x0000FFFFFFFFF000

// ARMv8-A PTE / descriptor flags
.equ PTE_VALID,     (1 << 0)
.equ PTE_TABLE,     3               // table descriptors have bits[1:0] = 0b11
.equ PTE_PAGE,      (1 << 1)
.equ PTE_ATTR_NORMAL, (1 << 2)      // MAIR Attr1 = Normal WB
.equ PTE_AF,        (1 << 10)
.equ PTE_SH_INNER,  (3 << 8)
.equ PTE_AP_EL0_RW, (1 << 6)
.equ PTE_NG,        (1 << 11)
.equ PTE_PXN,       (1 << 53)
.equ PTE_UXN,       (1 << 54)
.equ PTE_ATTR_WB,   (0 << 2)         // MAIR attr 0 (Normal WB)

// ESR_EL1 exception classes and fault status codes
.equ ESR_EC_IABORT_EL0, 0x20
.equ ESR_EC_DABORT_EL0, 0x24
.equ ESR_EC_SVC_EL0,    0x15
.equ ESR_FSC_MASK,      0x3F
.equ ESR_FSC_TRANS_L0,  0x04
.equ ESR_FSC_TRANS_L1,  0x05
.equ ESR_FSC_TRANS_L2,  0x06
.equ ESR_FSC_TRANS_L3,  0x07
.equ ESR_FSC_PERM_L3,   0x0F

// User VA bounds (TTBR0 split)
.equ USER_VA_MIN, 0x0000004000000000
.equ USER_VA_MAX, 0x0000008000000000

// Per-page metadata constants (must match kernel/mm/buddy.S)
.equ MM_BASE,          0x5A000000
.equ MM_PAGE_COUNT,    0x6000
.equ PF_SIZE,          40
.equ PF_OFF_PA,        0
.equ PF_OFF_REF,       8
.equ PF_OFF_FLAGS,     9
.equ PF_OFF_SWAP_OFF,  12
.equ PF_OFF_INODE,     16
.equ PF_OFF_FILE_OFF,  20
.equ PF_OFF_CLOCK_NXT, 24
.equ PF_OFF_TASK,      28
.equ PF_OFF_VA,        32
.equ PF_EVICTING,      (1 << 5)
.equ SWAP_PTE_TAG,     2
.equ SWAP_MAX_SLOTS,   4096

.equ PF_PRESENT,       (1 << 0)
.equ PF_ACCESSED,      (1 << 1)
.equ PF_DIRTY,         (1 << 2)
.equ PF_SWAPPED,       (1 << 3)
.equ PF_FILE_BACKED,   (1 << 4)
.equ PF_CLOCK_NONE,    0xFFFF
.equ VMA_TASKS,        8

.section .bss
.balign 8
.global g_user_vma_base
g_user_vma_base:
    .zero VMA_TASKS * 8
.global g_user_vma_length
g_user_vma_length:
    .zero VMA_TASKS * 8
.balign 8
g_swap_slot_bitmap:
    .zero SWAP_MAX_SLOTS / 8

.section .text
.align 4

// ------------------------------------------------------------
// el0_page_table_walk(ttbr0_base=x0, va=x1)
//   -> x0 = pointer to L3 PTE (or 0 if an upper table is missing)
//   -> x1 = L3 PTE value (0 if missing)
//   -> x2 = level reached (0, 1, 2, or 3)
// ------------------------------------------------------------
.global el0_page_table_walk
.type el0_page_table_walk, @function
el0_page_table_walk:
    and x9, x0, #PT_ADDR_MASK
    cbz x9, ptw_missing
    // Active task TTBR0 points at a cloned L1 root.
    lsr x10, x1, #PT_L1_SHIFT
    and x10, x10, #PT_INDEX_MASK
    add x11, x9, x10, lsl #3
    ldr x12, [x11]
    cbz x12, ptw_missing_l1
    and x13, x12, #3
    cmp x13, #PTE_TABLE
    b.eq ptw_l1_table
    mov x0, #0                       // L1 block, no L3 PTE pointer
    mov x1, x12
    mov x2, #1
    ret
ptw_l1_table:
    and x9, x12, #PT_ADDR_MASK

    // L2: return a block descriptor directly when this is a mapped 2 MiB page.
    lsr x10, x1, #PT_L2_SHIFT
    and x10, x10, #PT_INDEX_MASK
    add x11, x9, x10, lsl #3
    ldr x12, [x11]
    cbz x12, ptw_missing_l2
    and x13, x12, #3
    cmp x13, #PTE_TABLE
    b.eq ptw_l2_table
    mov x0, #0
    mov x1, x12
    mov x2, #2
    ret
ptw_l2_table:
    and x9, x12, #PT_ADDR_MASK

    // L3
    lsr x10, x1, #PT_L3_SHIFT
    and x10, x10, #PT_INDEX_MASK
    add x0, x9, x10, lsl #3
    ldr x1, [x0]
    mov x2, #3
    ret

ptw_missing_l1:
    mov x0, #0
    mov x1, #0
    mov x2, #1
    ret
ptw_missing_l2:
    mov x0, #0
    mov x1, #0
    mov x2, #2
    ret
ptw_missing:
    mov x0, #0
    mov x1, #0
    mov x2, #0
    ret
.size el0_page_table_walk, . - el0_page_table_walk

// ------------------------------------------------------------
// page_out(victim_frame=x0) -> x0 (freed PA or 0 on failure)
//   Clock-hand eviction over mm_clock_head circular list:
//   - Scans frames; skips PF_ACCESSED (clears bit, advances hand).
//   - Evicts first non-accessed frame.
//   - If PF_DIRTY and swap ready, writes 4 KiB page via afs_write_file.
//   - Unlinks from clock ring, clears flags, frees PA via buddy_free.
// ------------------------------------------------------------
.global page_out
.type page_out, @function
page_out:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                        // optional frame index hint

    bl mm_lock_acquire

    adrp x20, mm_clock_head
    add x20, x20, :lo12:mm_clock_head
    ldr x21, [x20, #8]                 // clock_count
    cbz x21, po_unlock_fail

    ldr x9, [x20]
    and w22, w9, #0xFFFF               // cur_idx = head
    mov w23, #PF_CLOCK_NONE
    cmp w22, w23
    b.eq po_unlock_fail

    cmp x19, #MM_PAGE_COUNT
    b.hs po_init_scan
    mov w22, w19

po_init_scan:
    adrp x24, mm_page_frames
    add x24, x24, :lo12:mm_page_frames
    lsl x25, x21, #1                   // bound: up to 2*count clock sweeps
    cbz x25, po_unlock_fail

po_scan_loop:
    mov x10, #PF_SIZE
    madd x26, x22, x10, x24            // &frames[cur_idx]
    ldrh w11, [x26, #PF_OFF_CLOCK_NXT]
    cmp w11, w23
    b.eq po_advance_fallback

    ldrb w12, [x26, #PF_OFF_FLAGS]
    tst w12, #PF_EVICTING
    b.ne po_advance
    tst w12, #PF_ACCESSED
    b.eq po_candidate

    // Second-chance: clear PF_ACCESSED and advance clock hand.
    bic w12, w12, #PF_ACCESSED
    strb w12, [x26, #PF_OFF_FLAGS]
po_advance:
    str w11, [x20]
    mov w22, w11
    subs x25, x25, #1
    b.ne po_scan_loop

po_candidate:
    mov w22, w11                         // frame index selected by the clock scan
    ldr w27, [x26, #PF_OFF_TASK]
    cbz w27, po_advance
    ldr x28, [x26, #PF_OFF_VA]
    cbz x28, po_advance
    adrp x9, g_swap_ready
    add x9, x9, :lo12:g_swap_ready
    ldr x9, [x9]
    cbz x9, po_advance
    bl mm_swap_slot_alloc               // caller holds mm_lock
    cmn x0, #1
    b.eq po_advance
    mov x25, x0                         // swap slot
    mov x21, x25
    ldr x19, [x26, #PF_OFF_PA]          // victim PA
    ldrb w12, [x26, #PF_OFF_FLAGS]
    orr w12, w12, #PF_EVICTING
    strb w12, [x26, #PF_OFF_FLAGS]
    str w11, [x20]                      // advance hand while I/O runs
    bl mm_lock_release

    mov x0, x25
    mov x1, x19
    bl mm_swap_write_page
    cbnz x0, po_io_failed

    // Replace the live PTE with an invalid software swap marker.
    mov x0, x27
    mov x1, x28
    mov x2, #0
    bl page_table_walk
    cbz x0, po_io_failed
    lsl x9, x21, #12
    orr x9, x9, #SWAP_PTE_TAG
    str x9, [x0]
    dsb ishst
    lsl x9, x27, #48
    lsr x10, x28, #12              // TLBI VA operand carries VA[55:12]
    orr x9, x9, x10
    tlbi vaae1is, x9
    dsb ish
    isb

    bl mm_lock_acquire
    adrp x24, mm_page_frames
    add x24, x24, :lo12:mm_page_frames
    mov x10, #PF_SIZE
    madd x26, x22, x10, x24
    ldrb w12, [x26, #PF_OFF_FLAGS]
    mov w13, #(PF_DIRTY | PF_ACCESSED | PF_EVICTING | PF_PRESENT)
    bic w12, w12, w13
    orr w12, w12, #PF_SWAPPED
    strb w12, [x26, #PF_OFF_FLAGS]
    str w21, [x26, #PF_OFF_SWAP_OFF]
    bl mm_lock_release
    mov x0, x19
    bl buddy_free
    mov x0, x19
    b po_done

po_io_failed:
    bl mm_lock_acquire
    adrp x24, mm_page_frames
    add x24, x24, :lo12:mm_page_frames
    mov x10, #PF_SIZE
    madd x26, x22, x10, x24
    ldrb w12, [x26, #PF_OFF_FLAGS]
    bic w12, w12, #PF_EVICTING
    strb w12, [x26, #PF_OFF_FLAGS]
    mov x0, x21
    bl mm_swap_slot_free
    bl mm_lock_release
    b po_return_fail

po_advance_fallback:
    str w22, [x20]
    subs x25, x25, #1
    b.ne po_scan_loop
po_unlock_fail:
    bl mm_lock_release
po_return_fail:
    mov x0, #0
po_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size page_out, . - page_out

// Slot bitmap helpers. Callers serialize them with mm_lock.
.global mm_swap_slot_alloc
.type mm_swap_slot_alloc, @function
mm_swap_slot_alloc:
    adrp x9, g_swap_slot_bitmap
    add x9, x9, :lo12:g_swap_slot_bitmap
    mov x10, #0
1:
    cmp x10, #SWAP_MAX_SLOTS
    b.hs 3f
    lsr x11, x10, #3
    add x12, x9, x11
    ldrb w13, [x12]
    and x14, x10, #7
    mov x15, #1
    lsl x15, x15, x14
    tst w13, w15
    b.eq 2f
    add x10, x10, #1
    b 1b
2:
    orr w13, w13, w15
    strb w13, [x12]
    mov x0, x10
    ret
3:
    mov x0, #-1
    ret
.size mm_swap_slot_alloc, . - mm_swap_slot_alloc

.global mm_swap_slot_free
.type mm_swap_slot_free, @function
mm_swap_slot_free:
    cmp x0, #SWAP_MAX_SLOTS
    b.hs 2f
    stp x0, x30, [sp, #-16]!
    bl mm_swap_forget_slot
    ldp x0, x30, [sp], #16
    adrp x9, g_swap_slot_bitmap
    add x9, x9, :lo12:g_swap_slot_bitmap
    lsr x10, x0, #3
    add x9, x9, x10
    ldrb w11, [x9]
    and x10, x0, #7
    mov x12, #1
    lsl x12, x12, x10
    bic w11, w11, w12
    strb w11, [x9]
2:  ret
.size mm_swap_slot_free, . - mm_swap_slot_free

// ------------------------------------------------------------
// page_in(fault_va=x0, esr=x1) -> x0 (0 = handled, <0 = fault/kill)
// ------------------------------------------------------------
.global page_in
.type page_in, @function
page_in:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    mov x19, x0                        // fault_va
    mov x20, x1                        // esr

    // Only resolve faults inside a registered anonymous mmap region.
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x11, [x9, x10, lsl #3]
    cbz x11, pi_fail
    cmp x11, #VMA_TASKS
    b.hs pi_fail
    adrp x9, g_user_vma_base
    add x9, x9, :lo12:g_user_vma_base
    ldr x12, [x9, x11, lsl #3]
    cbz x12, pi_fail
    cmp x19, x12
    b.lo pi_fail
    adrp x9, g_user_vma_length
    add x9, x9, :lo12:g_user_vma_length
    ldr x13, [x9, x11, lsl #3]
    add x14, x12, x13
    cmp x19, x14
    b.hs pi_fail
    mov x26, x11                       // current task id

    lsr x9, x20, #26
    and x9, x9, #0x3F
    cmp x9, #ESR_EC_DABORT_EL0
    b.eq pi_check_va
    cmp x9, #ESR_EC_IABORT_EL0
    b.ne pi_fail

pi_check_va:
    and x9, x20, #ESR_FSC_MASK
    // 0x00-0x03 address-size faults and 0x04-0x07 translation faults both
    // mean "no valid PTE path yet" for a lazily reserved mmap region.
    cmp x9, #ESR_FSC_TRANS_L3
    b.ls pi_fsc_ok
pi_check_perm:
    cmp x9, #0x0D                  // permission fault, any translation level
    b.lo pi_fail
    cmp x9, #0x10
    b.hi pi_fail

pi_fsc_ok:
    movz x10, #0x0040, lsl #32
    cmp x19, x10
    b.lo pi_fail
    movz x10, #0x0080, lsl #32
    cmp x19, x10
    b.hs pi_fail

    and x21, x19, #PT_ADDR_MASK        // page_va

    mrs x22, ttbr0_el1
    mov x0, x22
    mov x1, x21
    bl el0_page_table_walk
    mov x23, x0                        // pte_ptr
    mov x24, x1                        // pte_val
    mov x27, #-1                       // no swap slot by default

    cbz x23, pi_alloc_page
    tst x24, #PTE_VALID
    b.ne pi_fail
    and x9, x24, #3
    cmp x9, #SWAP_PTE_TAG
    b.ne pi_alloc_page
    lsr x27, x24, #12                  // software swap-slot marker

pi_alloc_page:
    mov x0, #0x1000
    bl buddy_alloc
    cbnz x0, pi_have_page
    mov x0, #MM_PAGE_COUNT
    bl page_out
    cbz x0, pi_fail
    bl task_yield                    // fairness: hand CPU to other tasks on eviction
    mov x0, #0x1000
    bl buddy_alloc
    cbz x0, pi_fail

pi_have_page:
    mov x25, x0                        // new_pa
    cmn x27, #1
    b.eq pi_zero_page
    mov x0, x27
    mov x1, x25
    bl mm_swap_read_page
    cbnz x0, pi_free_fail
    bl mm_lock_acquire
    mov x0, x27
    bl mm_swap_slot_free
    bl mm_lock_release
    b pi_map_page

pi_zero_page:
    mov x0, x25
    add x1, x25, #0x1000
1:
    stp xzr, xzr, [x0], #16
    cmp x0, x1
    b.lo 1b

pi_map_page:
    cbz x23, pi_use_mapper
    mov x10, #PTE_VALID
    orr x10, x10, #PTE_PAGE
    orr x10, x10, #PTE_ATTR_NORMAL
    orr x10, x10, #PTE_AF
    orr x10, x10, #PTE_SH_INNER
    orr x10, x10, #PTE_AP_EL0_RW
    orr x10, x10, #PTE_NG
    lsr x9, x20, #26
    and x9, x9, #0x3F
    cmp x9, #ESR_EC_IABORT_EL0
    b.eq pi_store_pte
    orr x10, x10, #PTE_UXN
pi_store_pte:
    orr x10, x25, x10
    str x10, [x23]
    dsb ishst
    b pi_tlbi
pi_use_mapper:
    mov x0, x26
    mov x1, x21
    mov x2, x25
    mov x3, #1                         // user RW, non-executable
    bl user_map_page
    cbnz x0, pi_free_fail
pi_tlbi:
    lsr x9, x21, #12
    lsr x10, x22, #ASID_SHIFT
    and x10, x10, #ASID_MASK
    orr x9, x9, x10, lsl #48
    tlbi vaae1is, x9
    dsb ish
    isb
    // Associate the resident frame with its owning mapping for safe eviction.
    adrp x11, g_mm_base
    add x11, x11, :lo12:g_mm_base
    ldr x11, [x11]
    cbnz x11, 1f
    movz x11, #0x5A00, lsl #16
1:
    sub x9, x25, x11
    lsr x9, x9, #12
    adrp x10, mm_page_frames
    add x10, x10, :lo12:mm_page_frames
    mov x11, #PF_SIZE
    madd x10, x9, x11, x10
    str w26, [x10, #PF_OFF_TASK]
    str x21, [x10, #PF_OFF_VA]
    ldrb w12, [x10, #PF_OFF_FLAGS]
    orr w12, w12, #(PF_PRESENT | PF_ACCESSED)
    strb w12, [x10, #PF_OFF_FLAGS]
    mov x0, #0
    b pi_done
pi_free_fail:
    mov x0, x25
    bl buddy_free
pi_fail:
    mov x0, #-1
pi_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size page_in, . - page_in

.global el0_sync_entry
.type el0_sync_entry, @function
el0_sync_entry:
    sub sp, sp, #F_SIZE
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    stp x8, x9, [sp, #64]
    stp x10, x11, [sp, #80]
    stp x12, x13, [sp, #96]
    stp x14, x15, [sp, #112]
    stp x16, x17, [sp, #128]
    stp x18, x19, [sp, #144]
    stp x20, x21, [sp, #160]
    stp x22, x23, [sp, #176]
    stp x24, x25, [sp, #192]
    stp x26, x27, [sp, #208]
    stp x28, x29, [sp, #224]
    str x30, [sp, #F_X30]
    mrs x9, elr_el1
    str x9, [sp, #F_ELR]
    mrs x9, spsr_el1
    str x9, [sp, #F_SPSR]
    mrs x9, sp_el0
    str x9, [sp, #F_SP0]
    mrs x9, esr_el1
    str x9, [sp, #F_ESR]

    ldr x9, [sp, #F_ESR]
    lsr x9, x9, #26
    and x9, x9, #0x3f
    cmp x9, #ESR_EC_SVC_EL0
    b.eq el0_svc
    b el0_fault

el0_svc:
    msr daifclr, #2

    ldp x0, x1, [sp, #0]
    ldp x2, x3, [sp, #16]
    ldp x4, x5, [sp, #32]
    ldp x6, x7, [sp, #48]
    ldr x8, [sp, #64]
    bl syscall_dispatch

    msr daifset, #2
    str x0, [sp, #F_X0]

    ldr x0, [sp, #F_X0]
    ldp x2, x3, [sp, #16]
    ldp x4, x5, [sp, #32]
    ldp x6, x7, [sp, #48]
    ldp x8, x9, [sp, #64]
    ldp x10, x11, [sp, #80]
    ldp x12, x13, [sp, #96]
    ldp x14, x15, [sp, #112]
    ldp x16, x17, [sp, #128]
    ldp x18, x19, [sp, #144]
    ldp x20, x21, [sp, #160]
    ldp x22, x23, [sp, #176]
    ldp x24, x25, [sp, #192]
    ldp x26, x27, [sp, #208]
    ldp x28, x29, [sp, #224]
    ldr x30, [sp, #F_X30]
    ldr x1, [sp, #F_X1]

    ldr x9, [sp, #F_ELR]
    msr elr_el1, x9
    ldr x9, [sp, #F_SPSR]
    msr spsr_el1, x9
    ldr x9, [sp, #F_SP0]
    msr sp_el0, x9
    ldr x9, [sp, #72]                // user x9, after using x9 for system registers
    add sp, sp, #F_SIZE
    eret

// Rewritten el0_fault:
// 1. Inspect ESR EC & FSC and FAR_EL1.
// 2. Walk page tables to distinguish demand-paging hit (missing/invalid PTE
//    in user TTBR0 VA range with translation fault) from genuine violation.
// 3. On demand-paging hit, call page_in() and retry; otherwise log & kill task.
el0_fault:
    ldr x19, [sp, #F_ESR]
    mrs x20, far_el1

    lsr x9, x19, #26
    and x9, x9, #0x3F
    cmp x9, #ESR_EC_DABORT_EL0
    b.eq ef_check_va_range
    cmp x9, #ESR_EC_IABORT_EL0
    b.ne ef_kill_task

ef_check_va_range:
    movz x10, #0x0040, lsl #32
    cmp x20, x10
    b.lo ef_kill_task
    movz x10, #0x0080, lsl #32
    cmp x20, x10
    b.hs ef_kill_task

    and x11, x19, #ESR_FSC_MASK
    // 0x00-0x03 address-size and 0x04-0x07 translation faults both mean the
    // lazily reserved region has no PTE path yet; page_in decides.
    cmp x11, #ESR_FSC_TRANS_L3
    b.ls ef_walk
ef_check_perm:
    cmp x11, #0x0D                  // only page_in can claim a registered VMA
    b.lo ef_kill_task
    cmp x11, #0x10
    b.hi ef_kill_task
ef_walk:

    mrs x0, ttbr0_el1
    and x1, x20, #PT_ADDR_MASK
    bl el0_page_table_walk
    cbz x0, ef_try_page_in
    tst x1, #PTE_VALID
    b.ne ef_kill_task

ef_try_page_in:
    mov x0, x20
    mov x1, x19
    bl page_in
    cbz x0, el0_fault_retry

ef_kill_task:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adr x0, msg_el0_pid
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x1, [x9, x10, lsl #3]
    bl tp_log_hex
    adr x0, msg_el0_esrlog
    mov x1, x19
    bl tp_log_hex
    adr x0, msg_el0_farlog
    mov x1, x20
    bl tp_log_hex
    ldr x1, [sp, #(16 + F_ELR)]
    adr x0, msg_el0_elrlog
    bl tp_log_hex
    ldp x29, x30, [sp], #16
    adr x0, msg_el0_fault
    bl uart_puts
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x0, [x9, x10, lsl #3]
    bl uart_putdec
    adr x0, msg_el0_esr
    bl uart_puts
    ldr x0, [sp, #F_ESR]
    bl uart_puthex
    adr x0, msg_el0_far
    bl uart_puts
    mrs x0, far_el1
    bl uart_puthex
    adr x0, msg_el0_elr
    bl uart_puts
    ldr x0, [sp, #F_ELR]
    bl uart_puthex
    adr x0, msg_el0_killed
    bl uart_puts

    msr daifclr, #2

    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x0, [x9, x10, lsl #3]
    mov x1, #139
    bl task_exit
    bl task_yield
    b .

el0_fault_retry:
    msr daifset, #2
    ldp x0, x1, [sp, #0]
    ldp x2, x3, [sp, #16]
    ldp x4, x5, [sp, #32]
    ldp x6, x7, [sp, #48]
    ldp x8, x9, [sp, #64]
    ldp x10, x11, [sp, #80]
    ldp x12, x13, [sp, #96]
    ldp x14, x15, [sp, #112]
    ldp x16, x17, [sp, #128]
    ldp x18, x19, [sp, #144]
    ldp x20, x21, [sp, #160]
    ldp x22, x23, [sp, #176]
    ldp x24, x25, [sp, #192]
    ldp x26, x27, [sp, #208]
    ldp x28, x29, [sp, #224]
    ldr x30, [sp, #F_X30]
    ldr x9, [sp, #F_ELR]
    msr elr_el1, x9
    ldr x9, [sp, #F_SPSR]
    msr spsr_el1, x9
    ldr x9, [sp, #F_SP0]
    msr sp_el0, x9
    ldr x9, [sp, #72]                // user x9, after using x9 for system registers
    add sp, sp, #F_SIZE
    eret

.section .rodata
msg_el0_pid:    .asciz "EL0PID="
msg_el0_esrlog: .asciz "ESR="
msg_el0_farlog: .asciz "FAR="
msg_el0_elrlog: .asciz "ELR="
msg_el0_fault:  .asciz "EL0: killed task "
msg_el0_esr:    .asciz " ESR=0x"
msg_el0_far:    .asciz " FAR=0x"
msg_el0_elr:    .asciz " ELR=0x"
msg_el0_killed: .asciz "\r\n"
msg_crlf:       .asciz "\r\n"
#ifdef EL0_SELFTEST
msg_el0_start:  .asciz "EL0: created user task "
msg_el0_start2: .asciz " slab=0x"
msg_el0_nospace:.asciz "EL0: FAIL (no task slot or user table)\r\n"
#endif

#ifdef EL0_SELFTEST
.section .text
.align 4
.global el0_selftest_setup
.type el0_selftest_setup, @function
el0_selftest_setup:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x0, #0
    bl el0test_swap_init             // fake swap backing for the EL0 test image

    movz x0, #0x40, lsl #32
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #8, lsl #12
    movz x2, #0x40, lsl #32
    movk x2, #0x1F, lsl #16
    bl task_create_user
    cmn x0, #1
    b.eq el0_setup_fail
    mov x19, x0

    movz x9, #0x5000, lsl #16
    lsl x10, x19, #21
    add x9, x9, x10

    adrp x10, user_program_start
    add x10, x10, :lo12:user_program_start
    adrp x11, user_program_end
    add x11, x11, :lo12:user_program_end
1:
    cmp x10, x11
    b.hs 2f
    ldrb w12, [x10], #1
    strb w12, [x9], #1
    b 1b
2:
    dsb ish
    ic iallu
    dsb ish
    isb

    adr x0, msg_el0_start
    bl uart_puts
    mov x0, x19
    bl uart_putdec
    adr x0, msg_el0_start2
    bl uart_puts
    movz x0, #0x5000, lsl #16
    lsl x10, x19, #21
    add x0, x0, x10
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b el0_setup_done

el0_setup_fail:
    adr x0, msg_el0_nospace
    bl uart_puts

el0_setup_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#endif

// ------------------------------------------------------------
// Weak fallback stubs for builds without fs/ainafs/ainafs.S
// (e.g. default PLATFORM=qemu). Overridden automatically when
// fs/ainafs/ainafs.S is linked in.
// ------------------------------------------------------------
.section .bss
.align 8
.weak g_swap_ready
g_swap_ready:
    .zero 8

.weak g_swap_inode
g_swap_inode:
    .zero 8

.section .text
.align 4
.weak afs_read_file
.type afs_read_file, @function
afs_read_file:
    mov x0, #-19                   // -ENODEV
    ret
.size afs_read_file, . - afs_read_file

.weak afs_write_file
.type afs_write_file, @function
afs_write_file:
    mov x0, #-19                   // -ENODEV
    ret
.size afs_write_file, . - afs_write_file

#ifdef EL0_SELFTEST
.type el0test_swap_init, @function
.global el0test_swap_init
el0test_swap_init:
    adrp x9, g_swap_ready
    add x9, x9, :lo12:g_swap_ready
    mov x10, #1
    str x10, [x9]
    mov x0, #0
    ret
.size el0test_swap_init, . - el0test_swap_init

.type el0test_swap_read_page, @function
.global el0test_swap_read_page
el0test_swap_read_page:
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    cmp x0, #0
    b.ne 4f
    mov x19, x1
    adrp x20, g_el0_swap_test_page
    add x20, x20, :lo12:g_el0_swap_test_page
    mov x21, #0
2:  cmp x21, #0x1000
    b.hs 3f
    add x22, x20, x21
    ldp x9, x10, [x22]
    add x22, x19, x21
    stp x9, x10, [x22]
    add x21, x21, #16
    b 2b
3:  mov x0, #0
    b 5f
4:  mov x0, #-2
5:  ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ret
.size el0test_swap_read_page, . - el0test_swap_read_page

.type el0test_swap_write_page, @function
.global el0test_swap_write_page
el0test_swap_write_page:
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    cmp x0, #0
    b.ne 4f
    mov x19, x1
    adrp x20, g_el0_swap_test_page
    add x20, x20, :lo12:g_el0_swap_test_page
    mov x21, #0
2:  cmp x21, #0x1000
    b.hs 3f
    add x22, x19, x21
    ldp x9, x10, [x22]
    add x22, x20, x21
    stp x9, x10, [x22]
    add x21, x21, #16
    b 2b
3:  mov x0, #0
    b 5f
4:  mov x0, #-2
5:  ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ret
.size el0test_swap_write_page, . - el0test_swap_write_page

.section .bss
.balign 4096
g_el0_swap_test_page:
    .zero 4096
.section .text
#endif
