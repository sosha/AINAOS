// kernel/mm/buddy.S — Buddy physical page/block allocator (issue #168).
//
// Fixed identity-mapped arena (no NUMA, no hotplug, no virtual memory):
//   MM_BASE = 0x5C000000, MM_SIZE = 64 MiB -> [0x5C000000, 0x60000000)
// Why this address (documented magic address, #168):
//   - QEMU virt is launched with -m 512M: RAM = 0x40000000..0x5FFFFFFF
//     (tests/unit/*.sh), so the arena must end at or below 0x60000000.
//   - MT6795 BLU Pure XL RAM from the stock DTB is 0x40000000..0xEBFFFFFF
//     (PLAN.md, docs/PORTING.md).
//   - Existing fixed regions below it (hal/mmu_hal.S, platform_init.S,
//     docs/PORTING.md): user 2 MiB slabs 0x50000000..0x51000000, old
//     private big window 0x51000000..0x58000000 (now buddy-backed),
//     shared SHM 0x58000000..0x59000000, board backbuffer from
//     0x59000000 to ~0x59E10000.  0x5C000000 leaves that area untouched.
//
// Orders 0..14 = 4 KiB .. 64 MiB (acceptance minimum 4 KiB..4 MiB;
// larger orders back the >2 MiB user slab request).  Metadata:
//   mm_free_heads[order] — intrusive doubly-linked free list (next at
//                          block+0, prev at block+8) stored in free blocks.
//   mm_order_map[page]   — for a block's first 4 KiB page: 0 = not a
//                          block start; (order+1) = free block of that
//                          order; (order+1)|0x80 = allocated block.
//   mm_lock_word         — atomic spinlock word + saved DAIF of owner;
//                          IRQs are masked while held (IRQ-safe, SMP-safe).
// All .bss objects are 8-byte aligned and 8-byte sized to preserve the
// SCTLR_EL1.A alignment safety noted in docs/bringup-log.md (#231).

.equ MM_BASE,       0x5C000000
.equ MM_SIZE,       0x04000000        // 64 MiB
.equ MM_PAGE_SHIFT, 12
.equ MM_MAX_ORDER,  14                // 2^(12+14) = 64 MiB
.equ MM_PAGE_COUNT, 0x4000            // MM_SIZE / 4 KiB

.section .bss
.balign 8
mm_lock_word:
    .zero 16                           // +0 lock word, +8 saved DAIF
mm_free_heads:
    .zero 15 * 8                       // orders 0..14
mm_order_map:
    .zero MM_PAGE_COUNT                // 16384 bytes, 8-byte multiple
    .balign 8
.global g_mm_alloc_count
g_mm_alloc_count:
    .zero 8                            // successful buddy_alloc calls
.global g_mm_free_count
g_mm_free_count:
    .zero 8                            // successful buddy_free calls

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

// mm_init() — reset arena metadata and seed one order-14 (64 MiB) block.
.global mm_init
.type mm_init, @function
mm_init:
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
    adrp x9, mm_order_map
    add x9, x9, :lo12:mm_order_map
    mov x10, #0
    mov x11, #MM_PAGE_COUNT
mm_map_clear:
    cmp x10, x11
    b.hs mm_map_clear_done
    strb wzr, [x9, x10]
    add x10, x10, #1
    b mm_map_clear
mm_map_clear_done:
    // Seed the single 64 MiB block at MM_BASE on order 14's free list.
    movz x10, #0x5C00, lsl #16         // MM_BASE
    mov w11, #15                       // order 14 + 1 (free encoding)
    strb w11, [x9]                     // map[page 0] = 15
    adrp x9, mm_free_heads
    add x9, x9, :lo12:mm_free_heads
    str x10, [x9, #14 * 8]             // head[14] = MM_BASE
    str xzr, [x10]                     // free next = 0
    str xzr, [x10, #8]                 // free prev = 0
    ret
.size mm_init, . - mm_init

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
    movz x12, #0xC000
    movk x12, #0x5, lsl #16            // MM_BASE >> 12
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
    // x21 = block at order x20; split down to requested order x19.
ba_split:
    cmp x20, x19
    b.le ba_done_split
    mov w14, w20                      // child map value = current order = child_order+1
    sub x20, x20, #1
    mov x10, #0x1000
    lsl x10, x10, x20                  // child block size (2^(order+12))
    add x16, x21, x10                  // right buddy
    lsr x11, x16, #12
    sub x11, x11, x12                  // page index of right buddy
    strb w14, [x13, x11]               // right buddy free at child order
    ldr x14, [x9, x20, lsl #3]         // old head of order x20
    str x14, [x16]                     // right->next = old head
    str xzr, [x16, #8]                 // right->prev = 0
    cbz x14, ba_push_right_done
    str x16, [x14, #8]                 // old head->prev = right
ba_push_right_done:
    str x16, [x9, x20, lsl #3]         // head[order x20] = right
    b ba_split
ba_done_split:
    // x21 = block at order x19 (allocated). Tag it allocated.
    lsr x11, x21, #12
    sub x11, x11, x12                  // page index
    add x14, x19, #1
    orr w14, w14, #0x80
    strb w14, [x13, x11]               // map[block first page] = (order+1)|0x80
    adrp x14, g_mm_alloc_count
    add x14, x14, :lo12:g_mm_alloc_count
    ldr x15, [x14]
    add x15, x15, #1
    str x15, [x14]
    mov x22, x21                       // result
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
// Coalesces with its buddy while the buddy is free at the same order.
.global buddy_free
.type buddy_free, @function
buddy_free:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    cbz x0, bf_fail
    mov x19, x0
    movz x22, #0x5C00, lsl #16         // MM_BASE
    cmp x19, x22
    b.lo bf_fail
    lsr x12, x22, #12                  // MM_BASE >> 12
    mov x10, #0x4000                   // MM_SIZE >> 12 pages
    lsr x9, x19, #12                   // ptr page index absolute
    sub x11, x9, x12                   // page index within arena
    cmp x11, x10
    b.hs bf_fail
    tst x19, #0xFFF
    b.ne bf_fail                       // not 4 KiB aligned

    bl mm_lock_acquire
    adrp x13, mm_order_map
    add x13, x13, :lo12:mm_order_map
    adrp x9, mm_free_heads
    add x9, x9, :lo12:mm_free_heads
    lsr x11, x19, #12
    sub x11, x11, x12                  // page index
    ldrb w10, [x13, x11]
    cbz w10, bf_unlock_fail            // never allocated
    tst w10, #0x80
    b.eq bf_unlock_fail                // already free (double free)
    sub w20, w10, #1                   // order = (v & 0x7f) - 1 (v has 0x80)
    sub x20, x20, #0x80
    cmp x20, #MM_MAX_ORDER
    b.hi bf_unlock_fail
    mov x10, #0x1000
    lsl x10, x10, x20                  // block size
    sub x10, x10, #1                   // alignment mask
    tst x19, x10
    b.ne bf_unlock_fail                // not aligned to block size
    lsr x11, x19, #12
    sub x11, x11, x12
    strb wzr, [x13, x11]               // map[first page] = 0 while coalescing
bf_loop:
    cmp x20, #MM_MAX_ORDER
    b.ge bf_push
    mov x10, #0x1000
    lsl x10, x10, x20                  // block size
    eor x21, x19, x10                  // buddy address
    lsr x11, x21, #12
    sub x11, x11, x12                  // buddy page index
    ldrb w14, [x13, x11]               // w14 = buddy map value
    sub w5, w14, #1                    // w5 = vb - 1
    cmp w5, w20                        // vb == order+1 ?
    b.ne bf_push
    tst w14, #0x80                     // allocated bit must be clear
    b.ne bf_push
    // buddy is free at same order: unlink buddy from head[order] list.
    ldr x14, [x21]                     // buddy->next
    ldr x15, [x21, #8]                 // buddy->prev
    cbz x15, bf_unlink_head
    str x14, [x15]                     // prev->next = buddy->next
    b bf_unlink_tail
bf_unlink_head:
    str x14, [x9, x20, lsl #3]         // head = buddy->next
bf_unlink_tail:
    cbz x14, bf_merge_done
    str x15, [x14, #8]                 // next->prev = buddy->prev
bf_merge_done:
    // clear buddy's map entry (now interior of the merged parent)
    lsr x11, x21, #12
    sub x11, x11, x12
    strb wzr, [x13, x11]
    // parent = min(ptr, buddy)
    cmp x19, x21
    csel x19, x21, x19, hi
    add x20, x20, #1                   // coalesced order
    b bf_loop
bf_push:
    ldr x14, [x9, x20, lsl #3]         // old head
    str x14, [x19]                     // new->next = old head
    str xzr, [x19, #8]                 // new->prev = 0
    cbz x14, bf_link_done
    str x19, [x14, #8]                 // old head->prev = new
bf_link_done:
    str x19, [x9, x20, lsl #3]         // head[order] = new
    lsr x11, x19, #12
    sub x11, x11, x12
    add w14, w20, #1
    strb w14, [x13, x11]               // map[first page] = order+1 (free)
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
    mov x19, x0                        // out buffer
    bl mm_lock_acquire
    adrp x20, mm_free_heads
    add x20, x20, :lo12:mm_free_heads
    mov x9, #0                         // order = 0
    mov x21, #0                        // free_blocks total
    mov x22, #0                        // free_bytes total
    mov x23, #0                        // largest free order (0 if none)
    mov x24, #0                        // any free block seen flag
bgs_order_loop:
    cmp x9, #15
    b.hs bgs_order_done
    ldr x10, [x20, x9, lsl #3]         // head[order]
    mov x11, #0                        // blocks at this order
    mov x12, x10
bgs_walk:
    cbz x12, bgs_walk_done
    ldr x12, [x12]                     // next
    add x11, x11, #1
    b bgs_walk
bgs_walk_done:
    add x10, x9, #8                    // index 8 + order
    add x10, x19, x10, lsl #3
    str x11, [x10]                     // free_blocks_by_order[order]
    add x21, x21, x11
    cbz x11, bgs_no_largest
    mov x23, x9
    mov x24, #1
bgs_no_largest:
    // bytes = blocks * (4096 << order) = blocks << (12 + order)
    add x13, x9, #12
    lsl x14, x11, x13
    add x22, x22, x14
    add x9, x9, #1
    b bgs_order_loop
bgs_order_done:
    // Count allocated blocks by scanning the order map for the 0x80 tag.
    adrp x10, mm_order_map
    add x10, x10, :lo12:mm_order_map
    mov x11, #0                        // index
    mov x25, #0                        // allocated block count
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
    // total = 64 MiB; used = total - free
    movz x26, #0x0400, lsl #16         // 0x4000000 = 64 MiB
    sub x9, x26, x22                   // used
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
    str xzr, [x19, #184]               // [23] reserved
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

    // invalid: alloc(0) == 0
    mov x0, #0
    bl buddy_alloc
    cbnz x0, bs_fail

    // invalid: free(NULL) == -1
    mov x0, #0
    bl buddy_free
    cmn x0, #1
    b.ne bs_fail

    // alloc 4 KiB (order 0), 64 KiB (order 4), 4 MiB (order 10)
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

    // alignment checks
    tst x19, #0xFFF
    b.ne bs_fail
    tst x21, #0x3FFFFF
    b.ne bs_fail

    // free all three (out of order)
    mov x0, x20
    bl buddy_free
    cbnz x0, bs_fail
    mov x0, x19
    bl buddy_free
    cbnz x0, bs_fail
    mov x0, x21
    bl buddy_free
    cbnz x0, bs_fail

    // double free must be rejected
    mov x0, x21
    bl buddy_free
    cmn x0, #1
    b.ne bs_fail

    // coalescing/leak check: the whole 64 MiB arena must come back
    movz x0, #0x0400, lsl #16
    bl buddy_alloc
    cbz x0, bs_fail
    mov x22, x0
    movz x1, #0x5C00, lsl #16
    cmp x0, x1
    b.ne bs_fail

    // arena exhausted now
    mov x0, #0x1000
    bl buddy_alloc
    cbnz x0, bs_fail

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
