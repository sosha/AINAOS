// lib/ring.S — Generic lock-free SPSC fixed-element ring buffer.
// Capacity MUST be a power of two. Naturally aligned struct (24-byte header + data).
//
// Struct layout:
//   0x00 u32 head      (producer index, monotonic u32)
//   0x04 u32 tail      (consumer index, monotonic u32)
//   0x08 u32 mask      (capacity - 1)
//   0x0C u32 elem_size (bytes per element)
//   0x10 u32 drops     (producer full-ring drop counter)
//   0x14 u32 reserved
//   0x18 u8  data[...] (immediately follows header)

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ RING_HEAD_U32,    0x00
.equ RING_TAIL_U32,    0x04
.equ RING_MASK_U32,    0x08
.equ RING_ESIZE_U32,   0x0C
.equ RING_DROPS_U32,   0x10
.equ RING_DATA_OFF,    0x18

.section .text

// lib_ring_init(x0 = ring, w1 = capacity_pow2, w2 = elem_size) -> w0 = E_OK / EINVAL
FUNC_BEGIN lib_ring_init
    cbz w1, 1f
    sub w3, w1, #1
    tst w1, w3
    b.ne 1f                          // capacity must be power of two
    cbz w2, 1f
    str wzr, [x0, #RING_HEAD_U32]
    str wzr, [x0, #RING_TAIL_U32]
    str w3,  [x0, #RING_MASK_U32]
    str w2,  [x0, #RING_ESIZE_U32]
    str wzr, [x0, #RING_DROPS_U32]
    str wzr, [x0, #0x14]
    mov w0, #E_OK
    ret
1:
    mov w0, #EINVAL
    ret
FUNC_END lib_ring_init

// lib_ring_push(x0 = ring, x1 = elem_ptr) -> w0 = E_OK (0) or EAGAIN (-11) if full
FUNC_BEGIN lib_ring_push
    ldr w2, [x0, #RING_HEAD_U32]
    add x8, x0, #RING_TAIL_U32
    ldar w3, [x8]
    ldr w4, [x0, #RING_MASK_U32]
    sub w5, w2, w3
    cmp w5, w4
    b.hi 2f                          // full (count >= capacity)
    and w6, w2, w4                   // slot = head & mask
    ldr w7, [x0, #RING_ESIZE_U32]
    umull x6, w6, w7                 // byte offset
    add x6, x6, #RING_DATA_OFF
    add x6, x0, x6                   // dst = &data[slot]
    // copy w7 bytes from x1 to x6
1:
    cbz w7, 3f
    ldrb w5, [x1], #1
    strb w5, [x6], #1
    sub w7, w7, #1
    b 1b
3:
    add w2, w2, #1
    add x8, x0, #RING_HEAD_U32
    stlr w2, [x8]                    // publish after payload write
    mov w0, #E_OK
    ret
2:
    ldr w5, [x0, #RING_DROPS_U32]
    add w5, w5, #1
    str w5, [x0, #RING_DROPS_U32]
    mov w0, #EAGAIN
    ret
FUNC_END lib_ring_push

// lib_ring_pop(x0 = ring, x1 = out_elem_ptr) -> w0 = E_OK (0) or EAGAIN (-11) if empty
FUNC_BEGIN lib_ring_pop
    ldr w2, [x0, #RING_TAIL_U32]
    add x8, x0, #RING_HEAD_U32
    ldar w3, [x8]
    cmp w2, w3
    b.eq 2f                          // empty
    ldr w4, [x0, #RING_MASK_U32]
    and w6, w2, w4
    ldr w7, [x0, #RING_ESIZE_U32]
    umull x6, w6, w7
    add x6, x6, #RING_DATA_OFF
    add x6, x0, x6                   // src = &data[slot]
1:
    cbz w7, 3f
    ldrb w5, [x6], #1
    strb w5, [x1], #1
    sub w7, w7, #1
    b 1b
3:
    add w2, w2, #1
    add x8, x0, #RING_TAIL_U32
    stlr w2, [x8]                    // free slot after payload read
    mov w0, #E_OK
    ret
2:
    mov w0, #EAGAIN
    ret
FUNC_END lib_ring_pop
