// kernel/mm/swap.S — compressed-RAM tier for anonymous page swap (#183).
//
// Slot IDs are allocated by kernel/el0.S. RLE-compressible pages are stored in
// a fixed 512-byte per-slot region; incompressible pages fall through to the
// AINA-FS swap file. A zero size denotes a disk-backed slot.

.equ SWAP_SLOTS,       4096
.equ RLE_SLOTS,        2048
.equ SWAP_SLOT_BYTES,  512
.equ PAGE_BYTES,       4096
.equ EIO,              -5

.section .bss
.balign 4096
.global g_swap_rle_pool
g_swap_rle_pool:
    .zero RLE_SLOTS * SWAP_SLOT_BYTES
.balign 8
.global g_swap_rle_sizes
g_swap_rle_sizes:
    .zero SWAP_SLOTS * 2

.section .text
.align 4

// mm_swap_write_page(slot=x0, source_page=x1) -> 0 / negative error.
.global mm_swap_write_page
.type mm_swap_write_page, @function
mm_swap_write_page:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    mov x19, x0                      // slot
    mov x20, x1                      // source
    cmp x19, #SWAP_SLOTS
    b.hs swap_write_invalid
    cmp x19, #RLE_SLOTS
    b.hs swap_write_disk             // reserve half the slot range for disk tier

    adrp x21, g_swap_rle_pool
    add x21, x21, :lo12:g_swap_rle_pool
    add x21, x21, x19, lsl #9        // slot * 512
    mov x22, #0                      // source offset
    mov x23, #0                      // encoded offset
swap_encode_run:
    cmp x22, #PAGE_BYTES
    b.hs swap_encode_done
    ldrb w24, [x20, x22]
    mov w25, #1                      // run length
    add x26, x22, #1
swap_count_run:
    cmp x26, #PAGE_BYTES
    b.hs swap_emit_run
    cmp w25, #255
    b.hs swap_emit_run
    ldrb w9, [x20, x26]
    cmp w9, w24
    b.ne swap_emit_run
    add x25, x25, #1
    add x26, x26, #1
    b swap_count_run
swap_emit_run:
    add x9, x23, #2
    cmp x9, #SWAP_SLOT_BYTES
    b.hi swap_write_disk
    strb w25, [x21, x23]
    add x10, x21, x23
    strb w24, [x10, #1]
    mov x23, x9
    mov x22, x26
    b swap_encode_run
swap_encode_done:
    cbz x23, swap_write_disk
    adrp x9, g_swap_rle_sizes
    add x9, x9, :lo12:g_swap_rle_sizes
    add x9, x9, x19, lsl #1
    strh w23, [x9]
    mov x0, #0
    b swap_write_return
swap_write_disk:
    adrp x9, g_swap_rle_sizes
    add x9, x9, :lo12:g_swap_rle_sizes
    add x9, x9, x19, lsl #1
    strh wzr, [x9]
    mov x0, x19
    mov x1, x20
#ifdef EL0_SELFTEST
    bl el0test_swap_write_page
#elif defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    bl afs_swap_write_page
#else
    mov x0, #EIO
#endif
    b swap_write_return
swap_write_invalid:
    mov x0, #-22
swap_write_return:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mm_swap_write_page, . - mm_swap_write_page

// mm_swap_read_page(slot=x0, destination_page=x1) -> 0 / negative error.
.global mm_swap_read_page
.type mm_swap_read_page, @function
mm_swap_read_page:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    mov x19, x0                      // slot
    mov x20, x1                      // destination
    cmp x19, #SWAP_SLOTS
    b.hs swap_read_invalid
    adrp x9, g_swap_rle_sizes
    add x9, x9, :lo12:g_swap_rle_sizes
    add x9, x9, x19, lsl #1
    ldrh w23, [x9]
    cbz w23, swap_read_disk
    cmp x19, #RLE_SLOTS
    b.hs swap_read_invalid

    adrp x21, g_swap_rle_pool
    add x21, x21, :lo12:g_swap_rle_pool
    add x21, x21, x19, lsl #9
    mov x22, #0                      // encoded offset
    mov x24, #0                      // output offset
swap_decode_run:
    cmp x22, x23
    b.hs swap_decode_done
    ldrb w25, [x21, x22]
    add x9, x21, x22
    ldrb w26, [x9, #1]
    cbz w25, swap_read_invalid
    add x22, x22, #2
swap_decode_byte:
    cmp x25, #0
    b.eq swap_decode_run
    cmp x24, #PAGE_BYTES
    b.hs swap_read_invalid
    strb w26, [x20, x24]
    add x24, x24, #1
    sub x25, x25, #1
    b swap_decode_byte
swap_decode_done:
    cmp x24, #PAGE_BYTES
    b.ne swap_read_invalid
    mov x0, #0
    b swap_read_return
swap_read_disk:
    mov x0, x19
    mov x1, x20
#ifdef EL0_SELFTEST
    bl el0test_swap_read_page
#elif defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    bl afs_swap_read_page
#else
    mov x0, #EIO
#endif
    b swap_read_return
swap_read_invalid:
    mov x0, #-5
swap_read_return:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mm_swap_read_page, . - mm_swap_read_page

// mm_swap_forget_slot(slot=x0): called under mm_lock when slot is released.
.global mm_swap_forget_slot
.type mm_swap_forget_slot, @function
mm_swap_forget_slot:
    cmp x0, #SWAP_SLOTS
    b.hs 1f
    adrp x9, g_swap_rle_sizes
    add x9, x9, :lo12:g_swap_rle_sizes
    add x9, x9, x0, lsl #1
    strh wzr, [x9]
1:  ret
.size mm_swap_forget_slot, . - mm_swap_forget_slot
