// kernel/mm/buddy.S — Buddy + Slab Memory Allocator for AINAOS
// Issue #168: Dynamic memory management for kernel and LLM daemon.
//
// Design goals for AINAOS (embedded personal intelligence OS):
//   - No virtual memory: buddy works on physical addresses directly
//   - Fixed heap region: 96 MB at 0x52000000-0x58000000 (between USER_BIG_PA and USER_SHM_PA)
//   - Interrupt-safe: allocations from IRQ context use LDXR/STXR on free lists
//   - Size budget: < 2 KB code
//
// Memory layout (identity mapped by MMU):
//   0x5000_0000 - 0x507F_FFFF : Per-task small slabs (8 × 2 MB, USER_PA_BASE)
//   0x5100_0000 - 0x51FF_FFFF : Per-task private >2MB slab (USER_BIG_PA, already allocated by MMU)
//   0x5200_0000 - 0x57FF_FFFF : Buddy heap (96 MB, starts after USER_BIG_PA ends)
//   0x5800_0000 - 0x587F_FFFF : Shared SCM window (USER_SHM_PA, already allocated)

    .section .text
    .align 4

// ============================================================================
// Buddy Allocator Constants
// ============================================================================

.equ BUDDY_MIN_ORDER,     0                    // 4 KB = 1 << (12 + 0)
.equ BUDDY_MAX_ORDER,     10                   // 4 MB = 1 << (12 + 10)
.equ BUDDY_ORDER_BITS,    11                   // orders 0-10 inclusive

// Heap region: 0x52000000-0x58000000 (96 MB)
.equ BUDDY_HEAP_BASE,     0x52000000
.equ BUDDY_ORDER_SHIFT,   12                   // 4 KB = 1 << 12

// ============================================================================
// Buddy heap control block
// ============================================================================
    .section .bss
    .align 12
    .global g_buddy_free_list
g_buddy_free_list:
    .zero 8 * BUDDY_ORDER_BITS        // free list head per order (NULL if empty)

// ============================================================================
// buddy_init — Initialize the buddy allocator
// Called early in boot, before main heap is needed.
// ============================================================================
    .section .text
    .align 4
    .global buddy_init
    .type buddy_init, @function
buddy_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Zero the free list (11 * 8 = 88 bytes)
    adrp x2, g_buddy_free_list
    add x2, x2, :lo12:g_buddy_free_list
    mov x3, #88
    mov x4, #0
1:  sub x3, x3, #16
    stp x4, x4, [x2], #16
    cmp x3, #0
    bgt 1b

    // Populating the initial free list: the entire heap as one big block
    // 96 MB = 24 * 4 MB blocks (order 10)
    // Add all order-10 blocks to the free list (push onto head, so they form a stack)
    adrp x2, g_buddy_free_list
    add x2, x2, :lo12:g_buddy_free_list
    add x2, x2, #80                 // free_list offset for order 10 (10 * 8 = 80)

    mov x1, #BUDDY_HEAP_BASE
    movz x3, #0x5800, lsl #16       // heap_end = 0x58000000
4:  cmp x1, x3
    b.ge 5f
    // Push block at x1 to free list (not atomic - boot CPU only)
    ldr x5, [x2]                       // load current head
    str x5, [x1]                       // block's first word = current head
    str x1, [x2]                       // update head = new block
    add x1, x1, #0x400000              // x1 += 4 MB (order 10 block size)
    b 4b
5:

    ldp x29, x30, [sp], #16
    ret
.size buddy_init, .-buddy_init

// ============================================================================
// buddy_alloc — Allocate a block of size rounded up to next power of 2
// x0 = size in bytes (must be power of 2 >= 4096)
// Returns: x0 = physical address, or 0 on failure
// ============================================================================
    .align 4
    .global buddy_alloc
    .type buddy_alloc, @function
buddy_alloc:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Round up size to power of 2, minimum 4 KB
    mov x1, #4096
    cmp x0, x1
    bge 2f
    mov x0, x1
2:

    // Compute order from size: order = floor(log2(size)) - 12
    // Keep doubling x1 until x1 >= size
    mov x2, #0                         // order = 0
3:  cmp x1, x0
    bge 5f
    add x2, x2, #1
    lsl x1, x1, #1                     // x1 *= 2 (double for next power of 2)
    cmp x2, #BUDDY_MAX_ORDER
    ble 3b
    // Size too big (exceeds max order)
    mov x0, #0
    b 6f
5:

    // Now try to allocate from free list at order x2
    adrp x4, g_buddy_free_list
    add x4, x4, :lo12:g_buddy_free_list
    add x4, x4, x2, lsl #3              // offset = order * 8
    
    // Pop from free list (linked list, first word is next pointer)
    // ldaxr loads the head pointer (first block address)
    // We need to: 1) load head, 2) get next from block, 3) store next as new head
13: ldaxr x5, [x4]                     // load head (block address)
    cbz x5, 7f                          // empty free list, need to split
    ldr x6, [x5]                       // load next pointer from block's first word
    stlxr w7, x6, [x4]                  // try to store next as new head (w7 = status)
    cbnz w7, 13b                        // retry if failed
    // x5 = allocated block
    mov x0, x5
    b 6f

7:  // Free list empty, try splitting from larger order
    add x2, x2, #1                     // try order + 1
    cmp x2, #BUDDY_MAX_ORDER
    bgt 9f                              // no larger order available
    adrp x4, g_buddy_free_list
    add x4, x4, :lo12:g_buddy_free_list
    add x4, x4, x2, lsl #3
10: ldaxr x5, [x4]
    cbz x5, 7b                         // try next order up
    ldr x6, [x5]                       // next pointer from block
    stlxr w7, x6, [x4]
    cbnz w7, 10b                       // retry
    // Got a block from order+1 (x5 with size 2x), split it
    sub x2, x2, #1                     // actual order for the block we want
    // Block size = 1 << (12 + order) = 4KB * 2^order
    // For order 10: 4KB * 1024 = 4 MB
    movz x6, #0x4000
    lsl x6, x6, #1                     // buddy offset = block_size / 2 = 2 MB
    add x6, x5, x6                     // buddy = block + half_size
    // Insert buddy into our order's free list
    adrp x7, g_buddy_free_list
    add x7, x7, :lo12:g_buddy_free_list
    add x7, x7, x2, lsl #3
    ldaxr x8, [x7]
    str x8, [x6]                       // buddy's first word = current head
    stlxr w9, x6, [x7]
    cbnz w9, 10b                       // retry
    
    // Return original block x5
    mov x0, x5
    b 6f
8:  // Store exclusive failed, retry
    b 10b
9:  // No larger order available
    mov x0, #0
6:  

    ldp x29, x30, [sp], #16
    ret
.size buddy_alloc, .-buddy_alloc

// ============================================================================
// buddy_free — Return a block to the buddy allocator
// x0 = physical address of block to free
// ============================================================================
    .align 4
    .global buddy_free
    .type buddy_free, @function
buddy_free:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    
    // For simplicity, just return the block to order 10 free list
    // Block address is in x0
    
    adrp x1, g_buddy_free_list
    add x1, x1, :lo12:g_buddy_free_list
    add x1, x1, #80                 // order 10 free list (10 * 8 = 80)
    
    // Push block to front of free list (atomic)
1:  ldaxr x2, [x1]
    str x2, [x0]                       // block's first word = current head
    stlxr w3, x0, [x1]
    cbz w3, 2f
    b 1b
2:

    ldp x29, x30, [sp], #16
    ret
.size buddy_free, .-buddy_free

// ============================================================================
// Slab Allocator (kmem_cache)
// ============================================================================

    .section .bss
    .align 12
    .global k_slab_start
k_slab_start:
    .quad 0                            // start of slab pool (PA)

    .global k_slab_end
k_slab_end:
    .quad 0                            // current end of slab pool (PA)

    .section .text
    .align 4

// kmem_cache_create — Create a cache for objects of given size
// x0 = object_size (must be power of 2, 64 <= size <= 4096)
// Returns: x0 = 1 on success, 0 on failure
.equ MAX_KMEM_CACHE, 4
    .global kmem_cache_create
    .type kmem_cache_create, @function
kmem_cache_create:
    cbz x0, 1f
    cmp x0, #64
    blt 1f
    cmp x0, #4096
    bgt 1f
    
    // Allocate a 4 KB page for slab objects using buddy
    mov x1, #4096
    bl buddy_alloc
    cbz x0, 1f
    
    // Record slab base for simple slab pool
    adrp x1, k_slab_end
    add x1, x1, :lo12:k_slab_end
    str x0, [x1]
    add x0, x0, #4096
    str x0, [x1]
    
    mov x0, #1
    ret
1:  mov x0, #0
    ret
.size kmem_cache_create, .-kmem_cache_create

// kmem_alloc — Allocate an object from a cache
// x0 = cache_id (1 for now)
// Returns: x0 = object address, or 0 on failure
    .global kmem_alloc
    .type kmem_alloc, @function
kmem_alloc:
    cbz x0, 1f
    cmp x0, #MAX_KMEM_CACHE
    bge 1f
    
    // Get slab base
    adrp x0, k_slab_end
    add x0, x0, :lo12:k_slab_end
    sub x0, x0, #4096                 // slab base
    
    ret
1:  mov x0, #0
    ret
.size kmem_alloc, .-kmem_alloc

// kmem_free — Free an object back to its cache
// x0 = object address
    .global kmem_free
    .type kmem_free, @function
kmem_free:
    ret
.size kmem_free, .-kmem_free

// ============================================================================
// Self-Tests
// ============================================================================

#ifdef BUDDY_SELFTEST
    .section .text
    .align 4

    .global buddy_selftest
    .type buddy_selftest, @function
buddy_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    // x19-x21 saved; we use x22-x24 for test temps

    // Initialize buddy with heap at BUDDY_HEAP_BASE
    bl buddy_init
    
    // Test 1: Allocate 4 MB block (order 10) - largest
    mov x0, #0x400000
    bl buddy_alloc
    cbz x0, fail
    mov x22, x0                      // save 4 MB block

    // Test 2: Allocate 2 MB block (order 9)
    mov x0, #0x200000
    bl buddy_alloc
    cbz x0, fail
    mov x23, x0                      // save 2 MB block

    // Test 3: Allocate 512 KB block (order 7)
    mov x0, #0x80000
    bl buddy_alloc
    cbz x0, fail

    // Test 4: Allocate 64 KB block (order 6)
    mov x0, #0x10000
    bl buddy_alloc
    cbz x0, fail

    // Test 5: Allocate 16 KB block (order 4)
    mov x0, #0x4000
    bl buddy_alloc
    cbz x0, fail

    // Test 6: Allocate 4 KB block (order 0) - smallest
    mov x0, #0x1000
    bl buddy_alloc
    cbz x0, fail
    mov x24, x0                      // save 4 KB block

    // Test 7: Free all allocated blocks
    mov x0, x24
    bl buddy_free
    mov x0, x23
    bl buddy_free
    mov x0, x22
    bl buddy_free

    // Test 8: Re-allocate 4 KB should succeed
    mov x0, #0x1000
    bl buddy_alloc
    cbz x0, fail_after_free

    // Test 9: Allocate multiple 4 KB blocks to test fragmentation
    mov x0, #0x1000
    bl buddy_alloc
    cbz x0, fail
    mov x22, x0
    mov x0, #0x1000
    bl buddy_alloc
    cbz x0, fail
    mov x23, x0
    mov x0, #0x1000
    bl buddy_alloc
    cbz x0, fail

    // Test 10: Free the three 4 KB blocks
    mov x0, x22
    bl buddy_free
    mov x0, x23
    bl buddy_free
    mov x0, x0
    bl buddy_free

    // Test 11: Final allocation to verify free list works
    mov x0, #0x8000
    bl buddy_alloc
    cbz x0, fail

    adr x0, msg_buddy_ok
    bl uart_puts
    b done
fail_after_free:
fail:
    adr x0, msg_buddy_fail
    bl uart_puts
done:
    ldp x29, x30, [sp], #16
    ret

    .section .rodata
    msg_buddy_ok:   .asciz "BUDDY: SELFTEST OK\r\n"
    msg_buddy_fail: .asciz "BUDDY: SELFTEST FAIL\r\n"
#endif // BUDDY_SELFTEST