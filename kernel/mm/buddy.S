// kernel/mm/buddy.S — Buddy physical page/block allocator (issue #168).
//
// Fixed identity-mapped arena (no NUMA, no hotplug, no virtual memory):
//   MM_BASE = 0x5A000000, MM_SIZE = 96 MiB -> [0x5A000000, 0x60000000)
// Why this address (documented magic address, #168):
//   - QEMU virt is launched with -m 512M: RAM = 0x40000000..0x5FFFFFFF
//     (tests/unit/*.sh), so the arena must end at or below 0x60000000.
//   - MT6795 BLU Pure XL RAM from the stock DTB is 0x40000000..0xEBFFFFFF
//     (PLAN.md, docs/PORTING.md).
//   - Existing fixed regions below it (hal/mmu_hal.S, platform_init.S,
//     docs/PORTING.md): user 2 MiB slabs 0x50000000..0x51000000, old
//     private big slabs 0x51000000..0x58000000,
//     shared SHM 0x58000000..0x59000000, board backbuffer from
//     0x59000000 to ~0x59E10000.  The arena starts at 0x5A000000, after
//     that framebuffer, and ends at QEMU's 512 MiB RAM limit.
//
// Orders 0..13 = 4 KiB .. 32 MiB (acceptance minimum 4 KiB..4 MiB;
// three order-13 blocks cover the 96 MiB arena).  Metadata:
//   mm_free_heads[order] — intrusive doubly-linked free list (next at
//                          block+0, prev at block+8) stored in free blocks.
//   mm_order_map[page]   — for a block's first 4 KiB page: 0 = not a
//                          block start; (order+1) = free block of that
//                          order; (order+1)|0x80 = allocated block.
//   mm_lock_word         — atomic spinlock word + saved DAIF of owner;
//                          IRQs are masked while held (IRQ-safe, SMP-safe).
//   mm_page_frames[page] — 32-byte per-page metadata (PA, ref_count, flags,
//                          swap_offset, file_inode, file_offset, clock_next).
//   mm_clock_head        — circular clock-hand list head (0xFFFF = empty)
//                          + mm_clock_count.
// All .bss objects are 8-byte aligned and explicitly padded to preserve
// SCTLR_EL1.A alignment safety (#231).

.include "include/board_desc.inc"

.equ MM_BASE,          0x5A000000
.equ MM_SIZE,          0x06000000        // 96 MiB
.equ MM_PAGE_SHIFT,    12
.equ MM_MAX_ORDER,     13                // 2^(12+13) = 32 MiB
.equ MM_PAGE_COUNT,    0x6000            // MM_SIZE / 4 KiB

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

.equ PF_PRESENT,       (1 << 0)
.equ PF_ACCESSED,      (1 << 1)
.equ PF_DIRTY,         (1 << 2)
.equ PF_SWAPPED,       (1 << 3)
.equ PF_FILE_BACKED,   (1 << 4)
.equ PF_CLOCK_NONE,    0xFFFF

.section .bss
.balign 8
mm_lock_word:
    .zero 16                           // +0 lock word, +8 saved DAIF
mm_free_heads:
    .zero 15 * 8                       // orders 0..14
mm_order_map:
    .zero MM_PAGE_COUNT                // 24576 bytes, 8-byte multiple
    .balign 8
.global g_mm_alloc_count
g_mm_alloc_count:
    .zero 8                            // successful buddy_alloc calls
.global g_mm_free_count
g_mm_free_count:
    .zero 8                            // successful buddy_free calls
.global mm_clock_head
mm_clock_head:
    .zero 8                            // low 16 bits = head page idx, 0xFFFF = empty
.global mm_clock_count
mm_clock_count:
    .zero 8                            // frames currently in clock ring
.global g_mm_base
g_mm_base:
    .zero 8                            // active buddy arena base PA (from g_board_desc)
.global g_mm_size
g_mm_size:
    .zero 8                            // active buddy arena size (clamped <= MM_SIZE)
.global g_mm_page_count
g_mm_page_count:
    .zero 8                            // g_mm_size >> 12
    .balign 8
.global mm_page_frames
mm_page_frames:
    .zero MM_PAGE_COUNT * PF_SIZE      // 960 KiB, 8-byte aligned

.section .text
.align 4

// mm_lock_acquire() — mask IRQs, take the allocator spinlock, save DAIF.
// Preserves all caller args in x0-x13/x19-x24; clobbers only x14-x17.
.type mm_lock_acquire, @function
.global mm_lock_acquire
mm_lock_acquire:
    adrp x14, mm_lock_word
    add x14, x14, :lo12:mm_lock_word
    mrs x15, daif
    msr daifset, #3                    // mask IRQ/FIQ/debug
    mov w16, #1
mm_lock_spin:
    ldaxr w17, [x14]
    cbnz w17, mm_lock_spin
    stxr w17, w16, [x14]
    cbnz w17, mm_lock_spin
    str x15, [x14, #8]                 // save IRQ state for release
    ret
.size mm_lock_acquire, . - mm_lock_acquire

// mm_lock_release() — release the spinlock and restore DAIF.
.type mm_lock_release, @function
.global mm_lock_release
mm_lock_release:
    adrp x14, mm_lock_word
    add x14, x14, :lo12:mm_lock_word
    ldr x15, [x14, #8]
    stlr wzr, [x14]
    msr daif, x15
    ret
.size mm_lock_release, . - mm_lock_release

// mm_pf_from_index(x0 = page_idx) -> x0 = &mm_page_frames[page_idx]
.global mm_pf_from_index
.type mm_pf_from_index, @function
mm_pf_from_index:
    adrp x9, mm_page_frames
    add x9, x9, :lo12:mm_page_frames
    mov x10, #PF_SIZE
    madd x0, x0, x10, x9
    ret
.size mm_pf_from_index, . - mm_pf_from_index

// mm_clock_insert(w0 = page_idx) — insert unlinked frame into circular clock list.
// Caller must hold mm_lock_acquire. Clobbers x9-x14.
.global mm_clock_insert
.type mm_clock_insert, @function
mm_clock_insert:
    cmp w0, #MM_PAGE_COUNT
    b.hs mci_done
    adrp x9, mm_page_frames
    add x9, x9, :lo12:mm_page_frames
    mov x10, #PF_SIZE
    madd x11, x0, x10, x9              // &frames[idx]
    ldrh w12, [x11, #PF_OFF_CLOCK_NXT]
    mov w13, #PF_CLOCK_NONE
    cmp w12, w13
    b.ne mci_done                      // already in ring

    adrp x14, mm_clock_head
    add x14, x14, :lo12:mm_clock_head
    ldr x12, [x14]
    and w12, w12, #0xFFFF
    cmp w12, w13
    b.ne mci_splice
    // Empty ring: self-loop.
    strh w0, [x11, #PF_OFF_CLOCK_NXT]
    str x0, [x14]
    mov x10, #1
    str x10, [x14, #8]
    ret
mci_splice:
    // O(1) splice right after head.
    madd x10, x12, x10, x9              // &frames[head]
    ldrh w13, [x10, #PF_OFF_CLOCK_NXT]
    strh w13, [x11, #PF_OFF_CLOCK_NXT]
    strh w0, [x10, #PF_OFF_CLOCK_NXT]
    ldr x10, [x14, #8]
    add x10, x10, #1
    str x10, [x14, #8]
mci_done:
    ret
.size mm_clock_insert, . - mm_clock_insert

// mm_clock_remove(w0 = page_idx) — unlink frame from circular clock list.
// Caller must hold mm_lock_acquire. Clobbers x9-x16.
.global mm_clock_remove
.type mm_clock_remove, @function
mm_clock_remove:
    cmp w0, #MM_PAGE_COUNT
    b.hs mcr_done
    adrp x9, mm_page_frames
    add x9, x9, :lo12:mm_page_frames
    mov x10, #PF_SIZE
    madd x11, x0, x10, x9              // &frames[idx]
    ldrh w12, [x11, #PF_OFF_CLOCK_NXT]
    mov w13, #PF_CLOCK_NONE
    cmp w12, w13
    b.eq mcr_done

    adrp x14, mm_clock_head
    add x14, x14, :lo12:mm_clock_head
    ldr x15, [x14, #8]
    cmp x15, #1
    b.hi mcr_find_prev
    strh w13, [x11, #PF_OFF_CLOCK_NXT]
    str x13, [x14]
    str xzr, [x14, #8]
    ret
mcr_find_prev:
    mov w16, w12                       // cur = idx->clock_next
mcr_loop:
    madd x10, x16, x10, x9
    ldrh w13, [x10, #PF_OFF_CLOCK_NXT]
    cmp w13, w0
    b.eq mcr_found_prev
    mov w16, w13
    mov x10, #PF_SIZE
    b mcr_loop
mcr_found_prev:
    strh w12, [x10, #PF_OFF_CLOCK_NXT]
    mov w13, #PF_CLOCK_NONE
    strh w13, [x11, #PF_OFF_CLOCK_NXT]
    ldr x13, [x14]
    and w13, w13, #0xFFFF
    cmp w13, w0
    b.ne mcr_dec
    str x12, [x14]
mcr_dec:
    sub x15, x15, #1
    str x15, [x14, #8]
mcr_done:
    ret
.size mm_clock_remove, . - mm_clock_remove

// mm_init() — reset arena metadata, page frames, clock ring, and seed order 14.
.global mm_init
.type mm_init, @function
mm_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adrp x9, mm_lock_word
    add x9, x9, :lo12:mm_lock_word
    str xzr, [x9]
    adrp x9, g_mm_alloc_count
    add x9, x9, :lo12:g_mm_alloc_count
    str xzr, [x9]
    str xzr, [x9, #8]                  // g_mm_free_count follows immediately

    adrp x9, mm_free_heads
    add x9, x9, :lo12:mm_free_heads
    mov x10, #0
mm_head_clear:
    cmp x10, #15
    b.hs mm_head_clear_done
    str xzr, [x9, x10, lsl #3]
    add x10, x10, #1
    b mm_head_clear
mm_head_clear_done:

    // Resolve buddy arena bounds from g_board_desc (fallback to MM_BASE/MM_SIZE).
    adrp x9, g_board_desc
    add x9, x9, :lo12:g_board_desc
    ldr x10, [x9, #BD_OFF_BUDDY_BASE_U64]
    ldr x11, [x9, #BD_OFF_BUDDY_SIZE_U64]
    movz x12, #0x5A00, lsl #16         // MM_BASE default
    cbz x10, 1f
    mov x12, x10
1:
    movz x13, #0x0600, lsl #16         // MM_SIZE cap (metadata static bound)
    cbz x11, 2f
    cmp x11, x13
    csel x13, x11, x13, ls
2:
    lsr x14, x13, #12                  // page count
    adrp x9, g_mm_base
    add x9, x9, :lo12:g_mm_base
    str x12, [x9]
    str x13, [x9, #8]
    str x14, [x9, #16]

    adrp x9, mm_order_map
    add x9, x9, :lo12:mm_order_map
    mov x10, #0
    mov x11, x14
mm_map_clear:
    cmp x10, x11
    b.hs mm_map_clear_done
    strb wzr, [x9, x10]
    add x10, x10, #1
    b mm_map_clear
mm_map_clear_done:

    adrp x9, mm_clock_head
    add x9, x9, :lo12:mm_clock_head
    mov x10, #PF_CLOCK_NONE
    str x10, [x9]
    str xzr, [x9, #8]

    adrp x9, mm_page_frames
    add x9, x9, :lo12:mm_page_frames
    adrp x15, g_mm_base
    add x15, x15, :lo12:g_mm_base
    ldr x10, [x15]                     // pa = g_mm_base
    ldr x12, [x15, #16]                // g_mm_page_count
    mov x11, #0
    mov w13, #PF_CLOCK_NONE
pf_init_loop:
    cmp x11, x12
    b.hs pf_init_done
    str x10, [x9, #PF_OFF_PA]
    str xzr, [x9, #PF_OFF_REF]         // ref_count, flags, _pad0, swap_offset = 0
    str xzr, [x9, #PF_OFF_INODE]       // file_inode, file_offset = 0
    strh w13, [x9, #PF_OFF_CLOCK_NXT]
    str wzr, [x9, #PF_OFF_TASK]
    str xzr, [x9, #PF_OFF_VA]
    add x10, x10, #0x1000
    add x9, x9, #PF_SIZE
    add x11, x11, #1
    b pf_init_loop
pf_init_done:

    // Seed 32 MiB (order 13) blocks spanning g_mm_size starting at g_mm_base.
    adrp x9, g_mm_base
    add x9, x9, :lo12:g_mm_base
    ldr x10, [x9]                      // g_mm_base
    ldr x16, [x9, #8]                  // g_mm_size
    lsr x17, x16, #25                  // number of 32 MiB blocks
    cbz x17, mm_seed_done
    adrp x9, mm_order_map
    add x9, x9, :lo12:mm_order_map
    mov w11, #14                       // order 13 + 1 (free encoding)
    movz x15, #0x0200, lsl #16         // 32 MiB block stride
    mov x12, #0                        // block index
    mov x13, #0                        // prev block ptr
mm_seed_loop:
    cmp x12, x17
    b.hs mm_seed_done
    lsl x14, x12, #13                  // page idx = block_idx * 8192
    strb w11, [x9, x14]
    madd x14, x12, x15, x10            // block PA = base + block_idx * 32 MiB
    str x13, [x14, #8]                 // block->prev = prev
    str xzr, [x14]                     // block->next = 0
    cbz x13, 3f
    str x14, [x13]                     // prev->next = block
    b 4f
3:
    adrp x16, mm_free_heads
    add x16, x16, :lo12:mm_free_heads
    str x14, [x16, #13 * 8]            // head[13] = first block
4:
    mov x13, x14
    add x12, x12, #1
    b mm_seed_loop
mm_seed_done:

    ldp x29, x30, [sp], #16
    ret
.size mm_init, . - mm_init

// mm_model_arena(x0 = out_base_u64, x1 = out_size_u64) -> w0 = 0 or -19 (ENODEV)
// Exposes the board-defined GGUF model arena from g_board_desc (e.g. 1 GiB on MT6795).
.global mm_model_arena
.type mm_model_arena, @function
mm_model_arena:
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
.size mm_model_arena, . - mm_model_arena

// ---- buddy_alloc(x0 = size_bytes) -> x0 = physical address or 0 ----
.global buddy_alloc
.type buddy_alloc, @function
buddy_alloc:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    cbz x0, ba_fail
    add x9, x0, #0xFFF
    lsr x9, x9, #12                    // pages = ceil(size / 4 KiB)
    mov x19, #0                        // requested order
    cmp x9, #1
    b.ls ba_req_done
    sub x10, x9, #1
    clz x10, x10
    mov x11, #64
    sub x19, x11, x10
ba_req_done:
    cmp x19, #MM_MAX_ORDER
    b.hi ba_fail
    bl mm_lock_acquire
    adrp x9, mm_free_heads
    add x9, x9, :lo12:mm_free_heads
    adrp x13, mm_order_map
    add x13, x13, :lo12:mm_order_map
    adrp x12, g_mm_base
    add x12, x12, :lo12:g_mm_base
    ldr x12, [x12]
    cbnz x12, 1f
    movz x12, #0x5A00, lsl #16         // fallback MM_BASE
1:
    lsr x12, x12, #12                  // g_mm_base >> 12
    mov x20, x19
ba_find:
    cmp x20, #MM_MAX_ORDER
    b.hi ba_unlock_fail
    ldr x21, [x9, x20, lsl #3]         // head[order]
    cbnz x21, ba_found
    add x20, x20, #1
    b ba_find
ba_found:
    // Pop head of order x20 free list.
    ldr x22, [x21]                     // next
    str x22, [x9, x20, lsl #3]         // head = next
    cbz x22, ba_link_next_done
    str xzr, [x22, #8]                 // next->prev = 0
ba_link_next_done:
    // Split down to requested order x19.
ba_split:
    cmp x20, x19
    b.le ba_done_split
    mov w14, w20
    sub x20, x20, #1
    mov x10, #0x1000
    lsl x10, x10, x20
    add x16, x21, x10                  // right buddy
    lsr x11, x16, #12
    sub x11, x11, x12
    strb w14, [x13, x11]
    ldr x14, [x9, x20, lsl #3]
    str x14, [x16]
    str xzr, [x16, #8]
    cbz x14, ba_push_right_done
    str x16, [x14, #8]
ba_push_right_done:
    str x16, [x9, x20, lsl #3]
    b ba_split
ba_done_split:
    lsr x11, x21, #12
    sub x11, x11, x12                  // base page index
    add x14, x19, #1
    orr w14, w14, #0x80
    strb w14, [x13, x11]

    // Populate metadata for all pages in the allocated block.
    mov x10, #1
    lsl x10, x10, x19                  // block_pages = 1 << order
    adrp x13, mm_page_frames
    add x13, x13, :lo12:mm_page_frames
    mov x14, #PF_SIZE
    madd x15, x11, x14, x13
    mov x16, #0
ba_pf_loop:
    cmp x16, x10
    b.hs ba_pf_done
    mov w17, #1
    strb w17, [x15, #PF_OFF_REF]
    mov w17, #PF_PRESENT
    strb w17, [x15, #PF_OFF_FLAGS]
    str wzr, [x15, #PF_OFF_SWAP_OFF]
    str xzr, [x15, #PF_OFF_INODE]
    str wzr, [x15, #PF_OFF_TASK]
    str xzr, [x15, #PF_OFF_VA]
    add x15, x15, #PF_SIZE
    add x16, x16, #1
    b ba_pf_loop
ba_pf_done:
    mov w0, w11
    bl mm_clock_insert

    adrp x14, g_mm_alloc_count
    add x14, x14, :lo12:g_mm_alloc_count
    ldr x15, [x14]
    add x15, x15, #1
    str x15, [x14]
    mov x22, x21
    bl mm_lock_release
    mov x0, x22
    b ba_ret
ba_unlock_fail:
    bl mm_lock_release
ba_fail:
    mov x0, #0
ba_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size buddy_alloc, . - buddy_alloc

// ---- buddy_free(x0 = ptr) -> x0 = 0 on success, -1 on invalid/double free.
.global buddy_free
.type buddy_free, @function
buddy_free:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    cbz x0, bf_fail
    mov x19, x0
    adrp x22, g_mm_base
    add x22, x22, :lo12:g_mm_base
    ldr x10, [x22, #16]                // g_mm_page_count
    ldr x22, [x22]                     // g_mm_base
    cbnz x22, 1f
    movz x22, #0x5A00, lsl #16         // fallback MM_BASE
    mov x10, #MM_PAGE_COUNT
1:
    cmp x19, x22
    b.lo bf_fail
    lsr x12, x22, #12                  // g_mm_base >> 12
    lsr x9, x19, #12
    sub x11, x9, x12
    cmp x11, x10
    b.hs bf_fail
    tst x19, #0xFFF
    b.ne bf_fail

    bl mm_lock_acquire
    adrp x13, mm_order_map
    add x13, x13, :lo12:mm_order_map
    adrp x9, mm_free_heads
    add x9, x9, :lo12:mm_free_heads
    lsr x11, x19, #12
    sub x11, x11, x12
    ldrb w10, [x13, x11]
    cbz w10, bf_unlock_fail
    tst w10, #0x80
    b.eq bf_unlock_fail
    sub w20, w10, #1
    sub x20, x20, #0x80
    cmp x20, #MM_MAX_ORDER
    b.hi bf_unlock_fail
    mov x10, #0x1000
    lsl x10, x10, x20
    sub x10, x10, #1
    tst x19, x10
    b.ne bf_unlock_fail

    // Remove pages from clock ring and clear ref/flags/swap/file metadata.
    // mm_clock_remove clobbers x9-x16, so loop state lives in x23-x25.
    mov x10, #1
    lsl x23, x10, x20                  // block_pages = 1 << order
    mov x24, x11                       // base page index
    mov x25, #0                        // loop counter
bf_pf_clear_loop:
    cmp x25, x23
    b.hs bf_pf_clear_done
    add x14, x24, x25
    mov w0, w14
    bl mm_clock_remove                  // clobbers x9-x16, so re-derive idx
    add x14, x24, x25
    adrp x13, mm_order_map
    add x13, x13, :lo12:mm_order_map
    adrp x9, mm_free_heads
    add x9, x9, :lo12:mm_free_heads
    adrp x15, mm_page_frames
    add x15, x15, :lo12:mm_page_frames
    mov x17, #PF_SIZE
    madd x15, x14, x17, x15
    str xzr, [x15, #PF_OFF_REF]
    str xzr, [x15, #PF_OFF_INODE]
    str wzr, [x15, #PF_OFF_TASK]
    str xzr, [x15, #PF_OFF_VA]
    add x25, x25, #1
    b bf_pf_clear_loop
bf_pf_clear_done:
    lsr x12, x22, #12                   // MM_BASE >> 12 (clobbered above)
    strb wzr, [x13, x24]

bf_loop:
    cmp x20, #MM_MAX_ORDER
    b.ge bf_push
    mov x10, #0x1000
    lsl x10, x10, x20
    eor x21, x19, x10
    lsr x11, x21, #12
    sub x11, x11, x12
    ldrb w14, [x13, x11]
    sub w5, w14, #1
    cmp w5, w20
    b.ne bf_push
    tst w14, #0x80
    b.ne bf_push
    ldr x14, [x21]
    ldr x15, [x21, #8]
    cbz x15, bf_unlink_head
    str x14, [x15]
    b bf_unlink_tail
bf_unlink_head:
    str x14, [x9, x20, lsl #3]
bf_unlink_tail:
    cbz x14, bf_merge_done
    str x15, [x14, #8]
bf_merge_done:
    lsr x11, x21, #12
    sub x11, x11, x12
    strb wzr, [x13, x11]
    cmp x19, x21
    csel x19, x21, x19, hi
    add x20, x20, #1
    b bf_loop
bf_push:
    ldr x14, [x9, x20, lsl #3]
    str x14, [x19]
    str xzr, [x19, #8]
    cbz x14, bf_link_done
    str x19, [x14, #8]
bf_link_done:
    str x19, [x9, x20, lsl #3]
    lsr x11, x19, #12
    sub x11, x11, x12
    add w14, w20, #1
    strb w14, [x13, x11]
    adrp x14, g_mm_free_count
    add x14, x14, :lo12:g_mm_free_count
    ldr x15, [x14]
    add x15, x15, #1
    str x15, [x14]
    bl mm_lock_release
    mov x0, #0
    b bf_ret
bf_unlock_fail:
    bl mm_lock_release
bf_fail:
    mov x0, #-1
bf_ret:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size buddy_free, . - buddy_free

// ---------------------------------------------------------------------------
// buddy_get_stats(x0 = out pointer, 24 x u64):
//   [0]  total_bytes       [1]  free_bytes       [2]  used_bytes
//   [3]  free_blocks       [4]  allocated_blocks [5]  largest_free_order
//   [6]  alloc_count       [7]  free_count
//   [8..22] free_blocks_by_order[0..14]          [23] reserved (0)
// Safe to call with IRQs enabled; takes the allocator spinlock.
// ---------------------------------------------------------------------------
.global buddy_get_stats
.type buddy_get_stats, @function
buddy_get_stats:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    mov x19, x0
    bl mm_lock_acquire
    adrp x20, mm_free_heads
    add x20, x20, :lo12:mm_free_heads
    mov x9, #0
    mov x21, #0
    mov x22, #0
    mov x23, #0
    mov x24, #0
bgs_order_loop:
    cmp x9, #15
    b.hs bgs_order_done
    ldr x10, [x20, x9, lsl #3]
    mov x11, #0
    mov x12, x10
bgs_walk:
    cbz x12, bgs_walk_done
    ldr x12, [x12]
    add x11, x11, #1
    b bgs_walk
bgs_walk_done:
    add x10, x9, #8
    add x10, x19, x10, lsl #3
    str x11, [x10]
    add x21, x21, x11
    cbz x11, bgs_no_largest
    mov x23, x9
    mov x24, #1
bgs_no_largest:
    add x13, x9, #12
    lsl x14, x11, x13
    add x22, x22, x14
    add x9, x9, #1
    b bgs_order_loop
bgs_order_done:
    adrp x10, mm_order_map
    add x10, x10, :lo12:mm_order_map
    mov x11, #0
    mov x25, #0
bgs_map_loop:
    cmp x11, #MM_PAGE_COUNT
    b.hs bgs_map_done
    ldrb w12, [x10, x11]
    tst w12, #0x80
    b.eq bgs_map_next
    add x25, x25, #1
bgs_map_next:
    add x11, x11, #1
    b bgs_map_loop
bgs_map_done:
    adrp x26, g_mm_size
    add x26, x26, :lo12:g_mm_size
    ldr x26, [x26]
    cbnz x26, 1f
    movz x26, #0x0600, lsl #16         // fallback MM_SIZE = 96 MiB
1:
    sub x9, x26, x22
    str x26, [x19, #0]
    str x22, [x19, #8]
    str x9,  [x19, #16]
    str x21, [x19, #24]
    str x25, [x19, #32]
    cbz x24, bgs_no_free
    str x23, [x19, #40]
    b bgs_counts
bgs_no_free:
    mov x9, #0
    str x9, [x19, #40]
bgs_counts:
    adrp x10, g_mm_alloc_count
    add x10, x10, :lo12:g_mm_alloc_count
    ldr x11, [x10]
    ldr x12, [x10, #8]
    str x11, [x19, #48]
    str x12, [x19, #56]
    str xzr, [x19, #184]
    bl mm_lock_release
    mov x0, #0
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size buddy_get_stats, . - buddy_get_stats

// ---------------------------------------------------------------------------
// buddy_init() — compatibility alias for mm_init().
// ---------------------------------------------------------------------------
.global buddy_init
.type buddy_init, @function
buddy_init:
    b mm_init
.size buddy_init, . - buddy_init

#ifdef BUDDY_SELFTEST
.section .text
.align 4
.global buddy_selftest
.type buddy_selftest, @function
buddy_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x0, #0
    bl buddy_alloc
    cbnz x0, bs_fail

    mov x0, #0
    bl buddy_free
    cmn x0, #1
    b.ne bs_fail

    mov x0, #0x1000
    bl buddy_alloc
    cbz x0, bs_fail
    mov x19, x0
    mov x0, #0x10000
    bl buddy_alloc
    cbz x0, bs_fail
    mov x20, x0
    mov x0, #0x400000
    bl buddy_alloc
    cbz x0, bs_fail
    mov x21, x0

    tst x19, #0xFFF
    b.ne bs_fail
    tst x21, #0x3FFFFF
    b.ne bs_fail

    mov x0, x20
    bl buddy_free
    cbnz x0, bs_fail
    mov x0, x19
    bl buddy_free
    cbnz x0, bs_fail
    mov x0, x21
    bl buddy_free
    cbnz x0, bs_fail

    mov x0, x21
    bl buddy_free
    cmn x0, #1
    b.ne bs_fail

    movz x0, #0x0400, lsl #16         // 64 MiB exceeds the largest block
    bl buddy_alloc
    cbnz x0, bs_fail
    movz x0, #0x0200, lsl #16
    bl buddy_alloc
    cbz x0, bs_fail
    mov x22, x0
    movz x0, #0x0200, lsl #16         // allocate the other two 32 MiB blocks
    bl buddy_alloc
    cbz x0, bs_fail
    mov x19, x0
    movz x0, #0x0200, lsl #16
    bl buddy_alloc
    cbz x0, bs_fail
    mov x20, x0
    mov x0, #0x1000
    bl buddy_alloc
    cbnz x0, bs_fail

    mov x0, x20
    bl buddy_free
    cbnz x0, bs_fail
    mov x0, x19
    bl buddy_free
    cbnz x0, bs_fail
    mov x0, x22
    bl buddy_free
    cbnz x0, bs_fail

    movz x0, #0x0200, lsl #16         // coalescing restores 32 MiB blocks
    bl buddy_alloc
    cbz x0, bs_fail
    mov x22, x0
    tst x22, #0x1FFFFFF
    b.ne bs_fail
    mov x0, x22
    bl buddy_free
    cbnz x0, bs_fail

    adr x0, msg_buddy_ok
    bl uart_puts
    b bs_done
bs_fail:
    adr x0, msg_buddy_fail
    bl uart_puts
bs_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size buddy_selftest, . - buddy_selftest

.section .rodata
msg_buddy_ok:   .asciz "BUDDY: SELFTEST OK\r\n"
msg_buddy_fail: .asciz "BUDDY: SELFTEST FAIL\r\n"
#endif // BUDDY_SELFTEST
