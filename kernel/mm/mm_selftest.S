// kernel/mm/mm_selftest.S — QEMU acceptance self-test for issue #168.
//
// Built only with -DMM_SELFTEST (`make mmelf`, tests/unit/test_mm.sh).
// Runs after mm_init() at boot and checks, through the identity map:
//   - buddy alloc/free of every power-of-two block size (orders 0..14,
//     4 KiB..64 MiB; acceptance minimum 4 KiB..4 MiB), full capacity
//     allocation, exhaustion, signature/no-alias checks, free coalescing
//     back to the single 64 MiB block (leak check), invalid arguments.
//   - 4 MiB block every-page write/verify.
//   - slab caches (64 B IPC/TCB-like, 688 B TCB, 32 B inode-like):
//     create, fill to exhaustion, pattern verify, free, refill same count,
//     invalid/double-free rejection.

#ifdef MM_SELFTEST

.section .text
.align 4

// sel_slab_cycle(x0 = cache, x1 = minimum capacity) -> x0 = 0 / -1.
.type sel_slab_cycle, @function
sel_slab_cycle:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x22, #0
    mov x23, #0
sc_fill1:
    mov x0, x19
    bl kmem_alloc
    cbz x0, sc_fill1_done
    str x22, [x0]
    mov x22, x0
    str x0, [x0, #8]
    add x23, x23, #1
    b sc_fill1
sc_fill1_done:
    cmp x23, x20
    b.lo sc_fail
    mov x24, x22
sc_verify:
    cbz x24, sc_verified
    ldr x9, [x24, #8]
    cmp x9, x24
    b.ne sc_fail
    ldr x25, [x24]
    mov x0, x24
    bl kmem_free
    cbnz x0, sc_fail
    mov x24, x25
    b sc_verify
sc_verified:
    mov x26, x23
    mov x22, #0
    mov x23, #0
sc_fill2:
    mov x0, x19
    bl kmem_alloc
    cbz x0, sc_fill2_done
    str x22, [x0]
    mov x22, x0
    add x23, x23, #1
    b sc_fill2
sc_fill2_done:
    cmp x23, x26
    b.ne sc_fail
    mov x24, x22
sc_free2:
    cbz x24, sc_ok
    ldr x25, [x24]
    mov x0, x24
    bl kmem_free
    cbnz x0, sc_fail
    mov x24, x25
    b sc_free2
sc_ok:
    mov x0, #0
    b sc_ret
sc_fail:
    mov x0, #-1
sc_ret:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size sel_slab_cycle, . - sel_slab_cycle

.global mm_selftest
.type mm_selftest, @function
mm_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    adr x0, msg_mm_start
    bl uart_puts

    // ---- invalid arguments ----
    mov x0, #0
    bl buddy_alloc
    cbnz x0, mm_fail
    movz x0, #0x0401, lsl #16         // > 64 MiB arena
    bl buddy_alloc
    cbnz x0, mm_fail
    mov x0, #0
    bl buddy_free
    cmn x0, #1
    b.ne mm_fail
    movz x0, #0x5C00, lsl #16
    add x0, x0, #4                    // unaligned
    bl buddy_free
    cmn x0, #1
    b.ne mm_fail
    movz x0, #0x5C00, lsl #16
    bl buddy_free                     // was never allocated
    cmn x0, #1
    b.ne mm_fail

    // ---- every order 0..14: capacity, signatures, exhaustion, coalesce ----
    mov x19, #0
mm_order_loop:
    mov x9, #0x1000
    lsl x20, x9, x19                  // block size
    mov x21, #0x4000
    lsr x21, x21, x19                 // 64 MiB / block size
    mov x22, #0                       // allocation list head
    mov x23, x21
mm_alloc_loop:
    mov x0, x20
    bl buddy_alloc
    cbz x0, mm_fail
    str x22, [x0]
    mov x22, x0
    str x0, [x0, #8]
    add x9, x0, x20
    str x0, [x9, #-8]
    subs x23, x23, #1
    b.ne mm_alloc_loop

    // Arena must now be exhausted for this order.
    mov x0, x20
    bl buddy_alloc
    cbnz x0, mm_fail

    // Verify no overlap/corruption, then free everything.
    mov x24, x22
mm_verify_loop:
    cbz x24, mm_order_freed
    ldr x9, [x24, #8]
    cmp x9, x24
    b.ne mm_fail
    add x9, x24, x20
    ldr x9, [x9, #-8]
    cmp x9, x24
    b.ne mm_fail
    ldr x25, [x24]                    // next before block rejoins free list
    mov x0, x24
    bl buddy_free
    cmn x0, #1
    b.eq mm_fail
    mov x24, x25
    b mm_verify_loop

mm_order_freed:
    // Leak/coalesce check: whole 64 MiB must be available as one block.
    movz x0, #0x0400, lsl #16         // 64 MiB
    bl buddy_alloc
    movz x9, #0x5C00, lsl #16
    cmp x0, x9
    b.ne mm_fail
    bl buddy_free
    cmn x0, #1
    b.eq mm_fail
    add x19, x19, #1
    cmp x19, #15
    b.lt mm_order_loop

    // ---- 4 MiB block: write/verify every 4 KiB page through identity map ----
    movz x0, #0x0040, lsl #16
    bl buddy_alloc
    cbz x0, mm_fail
    mov x22, x0
    mov x23, #0
mm_fill:
    lsl x9, x23, #12
    add x9, x22, x9
    str x23, [x9]
    add x23, x23, #1
    cmp x23, #1024
    b.lo mm_fill
    mov x23, #0
mm_check:
    lsl x9, x23, #12
    add x9, x22, x9
    ldr x10, [x9]
    cmp x10, x23
    b.ne mm_fail
    add x23, x23, #1
    cmp x23, #1024
    b.lo mm_check
    mov x0, x22
    bl buddy_free
    cmn x0, #1
    b.eq mm_fail

    // ---- slab caches ----
    mov x19, #0
mm_cache_loop:
    adr x9, mm_cache_sizes
    ldr x0, [x9, x19, lsl #3]
    mov x1, #16
    bl kmem_cache_create
    cbz x0, mm_fail
    mov x20, x0
    mov x1, #16                       // target guarantees >= 16 slots
    bl sel_slab_cycle
    cbnz x0, mm_fail
    add x19, x19, #1
    cmp x19, #3
    b.lt mm_cache_loop

    // Double-free / bad pointer rejection.
    mov x0, #64
    mov x1, #16
    bl kmem_cache_create
    cbz x0, mm_fail
    mov x19, x0
    bl kmem_cache_alloc
    cbz x0, mm_fail
    mov x20, x0
    mov x0, x20
    bl kmem_cache_free
    cbnz x0, mm_fail
    mov x0, x20
    bl kmem_cache_free
    cmn x0, #1
    b.ne mm_fail
    mov x0, #0
    bl kmem_free
    cmn x0, #1
    b.ne mm_fail
    mov x0, #0x1234
    bl kmem_free
    cmn x0, #1
    b.ne mm_fail

    adr x0, msg_mm_pass
    bl uart_puts
    b mm_done
mm_fail:
    adr x0, msg_mm_fail
    bl uart_puts
mm_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mm_selftest, . - mm_selftest

.section .rodata
.balign 8
mm_cache_sizes:
    .quad 64
    .quad 688
    .quad 32
msg_mm_start:
    .asciz "MM-SELFTEST: start (buddy 4KiB..64MiB + slab)\r\n"
msg_mm_pass:
    .asciz "MM-SELFTEST: PASS\r\n"
msg_mm_fail:
    .asciz "MM-SELFTEST: FAIL\r\n"

#endif
