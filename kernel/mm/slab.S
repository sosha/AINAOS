// kernel/mm/slab.S — Fixed-size kernel slab caches on the buddy allocator (#168).
//
// API (all return physical addresses usable through the identity map):
//   kmem_cache_create(x0 = object_size, x1 = alignment) -> x0 = cache or 0
//       alignment <= 16 (objects are always 16-byte aligned; x1 is
//       accepted for call-site clarity and ignored).  A cache owns one
//       buddy block sized for at least 16 objects (clamped to orders 0..14).
//   kmem_alloc(x0 = cache) -> x0 = object pointer or 0 (cache exhausted)
//   kmem_free(x0 = object pointer) -> x0 = 0 on success, -1 if invalid or
//       double-freed.  The owning cache is found in the 16-byte chunk header
//       immediately before the object (magic + cache pointer).
//
// Layout of one cache (48 bytes, static table of 8; zero .bss means free):
//   +0 base, +8 slab_size, +16 stride, +24 free_head, +32 obj_size,
//   +40 capacity.
// Each object chunk is stride bytes: 16-byte header followed by object bytes.
// The free list links chunks through header+8; allocated headers hold a
// 32-bit "SLAB" magic.  All metadata is guarded by the buddy spinlock
// (mm_lock_acquire/mm_lock_release in kernel/mm/buddy.S).

.equ SLAB_MAX_CACHES, 8
.equ SLAB_CACHE_SIZE, 48
.equ SLAB_HDR_SIZE,   16
.equ SLAB_MAGIC,      0x534C4142   // "SLAB" (low 32 bits of header+8)

.section .bss
.balign 8
g_slab_caches:
    .zero SLAB_MAX_CACHES * SLAB_CACHE_SIZE

.section .text
.align 4

// kmem_cache_create(x0 = object_size, x1 = align) -> x0 = cache pointer or 0.
.global kmem_cache_create
.type kmem_cache_create, @function
kmem_cache_create:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    cbz x0, kc_fail
    mov x19, x0                       // object size
    // stride = align16(obj_size + 16)
    add x21, x19, #(SLAB_HDR_SIZE + 15)
    and x21, x21, #-16
    movz x9, #0x0040, lsl #16         // 4 MiB stride ceiling
    cmp x21, x9
    b.hi kc_fail

    // Target >= 16 objects: order = ceil_log2(ceil((stride*16)/4KiB)).
    lsl x9, x21, #4
    add x9, x9, #0xFFF
    lsr x9, x9, #12
    mov x20, #0                       // order
    cmp x9, #1
    b.ls 1f
    sub x10, x9, #1
    clz x10, x10
    mov x11, #64
    sub x20, x11, x10
    cmp x20, #14
    b.ls 1f
    mov x20, #14
1:
    mov x23, #0x1000
    lsl x23, x23, x20                 // block size
    mov x0, x23
    bl buddy_alloc
    cbz x0, kc_fail
    mov x20, x0                       // slab base
    udiv x24, x23, x21                // capacity (>= 1)
    cbz x24, kc_free_block

    // Build the intrusive free list from the last chunk back to chunk 0.
    mov x22, #0                       // next pointer
    sub x25, x24, #1                  // i
2:
    mul x26, x25, x21
    add x26, x20, x26                 // chunk
    str x22, [x26, #8]
    mov x22, x26                      // next = this chunk
    subs x25, x25, #1
    b.ge 2b
    // x22 now points at chunk 0 = free_head; x20=base, x23=slab_size,
    // x21=stride, x24=capacity.
    bl mm_lock_acquire
    adrp x9, g_slab_caches
    add x9, x9, :lo12:g_slab_caches
    mov x10, #0
3:
    cmp x10, #SLAB_MAX_CACHES
    b.hs kc_no_slot_locked
    mov x11, #SLAB_CACHE_SIZE
    mul x11, x10, x11
    add x25, x9, x11
    ldr x12, [x25]
    cbz x12, kc_slot_found
    add x10, x10, #1
    b 3b
kc_slot_found:
    str x20, [x25, #0]                // base (also marks slot used)
    str x23, [x25, #8]                // slab_size
    str x21, [x25, #16]               // stride
    str x22, [x25, #24]               // free_head
    str x19, [x25, #32]               // obj_size
    str x24, [x25, #40]               // capacity
    bl mm_lock_release
    mov x0, x25
    b kc_ret
kc_no_slot_locked:
    bl mm_lock_release
kc_free_block:
    mov x0, x20
    bl buddy_free
kc_fail:
    mov x0, #0
kc_ret:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size kmem_cache_create, . - kmem_cache_create


// ---------------------------------------------------------------------------
// slab_get_stats(x0 = out pointer, 4 x u64):
//   [0] caches_active   [1] objects_total
//   [2] objects_used    [3] slab_bytes (buddy memory owned by caches)
// ---------------------------------------------------------------------------
.global slab_get_stats
.type slab_get_stats, @function
slab_get_stats:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                       // out buffer
    bl mm_lock_acquire
    adrp x20, g_slab_caches
    add x20, x20, :lo12:g_slab_caches
    mov x9, #0                        // slot index
    mov x21, #0                       // caches active
    mov x22, #0                       // objects total
    mov x23, #0                       // objects used
    mov x24, #0                       // slab bytes
sgs_loop:
    cmp x9, #SLAB_MAX_CACHES
    b.hs sgs_done
    mov x10, #SLAB_CACHE_SIZE
    mul x10, x9, x10
    add x10, x20, x10                 // cache ptr
    ldr x11, [x10, #0]                // base
    cbz x11, sgs_next
    add x21, x21, #1
    ldr x11, [x10, #40]               // capacity
    add x22, x22, x11
    ldr x12, [x10, #24]               // free_head
    mov x13, #0                       // free count
sgs_free_walk:
    cbz x12, sgs_free_done
    ldr x12, [x12, #8]                // next free chunk
    add x13, x13, #1
    b sgs_free_walk
sgs_free_done:
    sub x11, x11, x13                 // used = capacity - free
    add x23, x23, x11
    ldr x11, [x10, #8]                // slab_size
    add x24, x24, x11
sgs_next:
    add x9, x9, #1
    b sgs_loop
sgs_done:
    str x21, [x19, #0]
    str x22, [x19, #8]
    str x23, [x19, #16]
    str x24, [x19, #24]
    bl mm_lock_release
    mov x0, #0
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size slab_get_stats, . - slab_get_stats

// kmem_alloc(x0 = cache) -> x0 = object pointer or 0.
.global kmem_alloc
.type kmem_alloc, @function
kmem_alloc:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    cbz x0, ka_fail
    mov x19, x0
    bl mm_lock_acquire
    ldr x20, [x19, #24]               // free_head
    cbz x20, ka_unlock_fail
    ldr x9, [x20, #8]                 // next free chunk
    str x9, [x19, #24]
    str x19, [x20, #0]                // owning cache
    movz w9, #0x4142
    movk w9, #0x534C, lsl #16         // "SLAB"
    str w9, [x20, #8]
    bl mm_lock_release
    add x0, x20, #SLAB_HDR_SIZE
    b ka_ret
ka_unlock_fail:
    bl mm_lock_release
ka_fail:
    mov x0, #0
ka_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size kmem_alloc, . - kmem_alloc

// Cache-specific API aliases required by allocator clients.
.global kmem_cache_alloc
.type kmem_cache_alloc, @function
kmem_cache_alloc:
    b kmem_alloc

// kmem_free(x0 = object pointer) -> x0 = 0 on success, -1 on error.
.global kmem_free
.type kmem_free, @function
kmem_free:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    cbz x0, kf_fail
    tst x0, #15
    b.ne kf_fail
    sub x19, x0, #SLAB_HDR_SIZE       // chunk header
    ldr w9, [x19, #8]
    movz w10, #0x4142
    movk w10, #0x534C, lsl #16
    cmp w9, w10
    b.ne kf_fail
    ldr x20, [x19, #0]                // cache pointer
    adrp x9, g_slab_caches
    add x9, x9, :lo12:g_slab_caches
    sub x10, x20, x9
    cmp x10, #(SLAB_MAX_CACHES * SLAB_CACHE_SIZE)
    b.hs kf_fail
    tst x20, #7
    b.ne kf_fail
    bl mm_lock_acquire
    ldr w9, [x19, #8]
    movz w10, #0x4142
    movk w10, #0x534C, lsl #16
    cmp w9, w10
    b.ne kf_unlock_fail               // raced/double free
    ldr x9, [x20, #24]
    str x9, [x19, #8]
    str x19, [x20, #24]
    bl mm_lock_release
    mov x0, #0
    b kf_ret
kf_unlock_fail:
    bl mm_lock_release
kf_fail:
    mov x0, #-1
kf_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size kmem_free, . - kmem_free

.global kmem_cache_free
.type kmem_cache_free, @function
kmem_cache_free:
    b kmem_free
