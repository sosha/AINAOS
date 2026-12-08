// drivers/fb_lk.S — Locate LK's pre-initialized framebuffer and draw a boot test pattern.
//
// Targets MT6795 LK handoff (#17, #38):
//   1. Reads active DISP_OVL0 hardware registers (0x1400C000) via guarded peek32:
//        +0x00C OVL_EN, +0x038 OVL_L0_SRC_SIZE, +0x044 OVL_L0_PITCH, +0xF40 OVL_L0_ADDR
//   2. Walks LK's DTB `/chosen` (`g_dtb_addr`) for `atag,videolfb*` properties.
//   3. Logs all discovered addresses/geometry over UART.
//   4. If a valid RAM fb_base is found, draws a high-contrast 32-bpp test pattern
//      and cleans D-cache lines to PoC so OVL0 scanout sees it immediately.

.equ OVL0_BASE,       0x1400C000
.equ OVL0_EN,         0x00C
.equ OVL0_L0_SIZE,    0x038
.equ OVL0_L0_PITCH,   0x044
.equ OVL0_L0_ADDR,    0xF40

.equ FB_DEF_WIDTH,    1440
.equ FB_DEF_HEIGHT,   2560
.equ FB_DEF_STRIDE,   5760          // 1440 * 4 bytes

.equ FDT_MAGIC_BE,    0xd00dfeed
.equ FDT_BEGIN_NODE,  1
.equ FDT_END_NODE,    2
.equ FDT_PROP,        3
.equ FDT_NOP,         4
.equ FDT_END,         9

.section .bss
.balign 8
.global g_fb_base
g_fb_base:
    .zero 8
.global g_fb_width
g_fb_width:
    .zero 4
.global g_fb_height
g_fb_height:
    .zero 4
.global g_fb_stride
g_fb_stride:
    .zero 4
.global g_fb_ovl_en
g_fb_ovl_en:
    .zero 4
.global g_fb_ovl_size
g_fb_ovl_size:
    .zero 4
.global g_fb_ovl_pitch
g_fb_ovl_pitch:
    .zero 4
.global g_fb_dtb_fb
g_fb_dtb_fb:
    .zero 8
.global g_fb_source
g_fb_source:
    .zero 4                         // 0 = none, 1 = OVL0, 2 = DTB

.section .text
.align 4

// cstr_eq(x0 = s1, x1 = s2) -> w0 = 1 if equal, 0 otherwise
// Preserves callee-saved registers; clobbers x9-x11.
.type cstr_eq, @function
cstr_eq:
    mov x9, x0
    mov x10, x1
1:
    ldrb w11, [x9], #1
    ldrb w12, [x10], #1
    cmp w11, w12
    b.ne 2f
    cbnz w11, 1b
    mov w0, #1
    ret
2:
    mov w0, #0
    ret

// fb_is_valid_ram(x0 = addr) -> w0 = 1 if within MT6795 3 GiB DRAM (0x40000000..0xFFFFFFFF), 0 otherwise.
// NOTE: LK reserves fb_base via mblock_reserve near the top of DRAM (0xEC000000..0xFFFFFFFF),
// outside Linux System RAM ranges in /proc/iomem.
.global fb_is_valid_ram
.type fb_is_valid_ram, @function
fb_is_valid_ram:
    tst x0, #3                       // must be 32-bit pixel aligned
    b.ne 1f
    movz x9, #0x4000, lsl #16        // 0x40000000 (start of DRAM)
    cmp x0, x9
    b.lo 1f
    movz x9, #0x0001, lsl #32        // 0x100000000 (4 GiB ceiling = end of 3 GiB DRAM)
    cmp x0, x9
    b.hs 1f
    mov w0, #1
    ret
1:
    mov w0, #0
    ret

// fb_lk_find_dtb(x0 = dtb_addr) -> x0 = fb_base or 0
// Safely scans FDT /chosen for atag,videolfb properties via peek32.
.global fb_lk_find_dtb
.type fb_lk_find_dtb, @function
fb_lk_find_dtb:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // x19 = dtb_addr
    cbz x19, dtb_none
    tst x19, #3
    b.ne dtb_none

    // Verify FDT magic (big-endian 0xd00dfeed) safely with peek32
    mov x1, x19
    bl peek32
    rev w0, w0
    movz w9, #0xd00d, lsl #16
    movk w9, #0xfeed
    cmp w0, w9
    b.ne dtb_none

    // totalsize (+0x04), off_dt_struct (+0x08), off_dt_strings (+0x0c)
    add x1, x19, #0x04
    bl peek32
    rev w20, w0                      // w20 = totalsize
    movz w9, #0x0040, lsl #16        // limit sanity check: 4 MiB
    cmp w20, #40
    b.lo dtb_none
    cmp w20, w9
    b.hi dtb_none

    add x1, x19, #0x08
    bl peek32
    rev w21, w0                      // w21 = off_dt_struct
    cmp w21, w20
    b.hs dtb_none

    add x1, x19, #0x0c
    bl peek32
    rev w22, w0                      // w22 = off_dt_strings
    cmp w22, w20
    b.hs dtb_none

    add x21, x19, x21                // x21 = cursor p in dt_struct
    add x20, x19, x20                // x20 = dtb end
    add x22, x19, x22                // x22 = dt_strings base
    mov w23, #0                      // w23 = node depth
    mov w24, #0                      // w24 = in_chosen flag
    mov x25, #0                      // x25 = low32 / candidate fb_base
    mov x26, #0                      // x26 = high32

dtb_loop:
    add x9, x21, #4
    cmp x9, x20
    b.hi dtb_done
    ldr w9, [x21], #4
    rev w9, w9                       // token

    cmp w9, #FDT_BEGIN_NODE
    b.eq dtb_begin_node
    cmp w9, #FDT_END_NODE
    b.eq dtb_end_node
    cmp w9, #FDT_PROP
    b.eq dtb_prop
    cmp w9, #FDT_NOP
    b.eq dtb_loop
    b dtb_done                       // FDT_END or unknown

dtb_begin_node:
    add w23, w23, #1
    cmp w23, #2
    b.ne 1f
    mov x0, x21
    adr x1, str_chosen
    bl cstr_eq
    cbz w0, 1f
    mov w24, #1
1:
    // Advance x21 past NUL-terminated node name, aligned up to 4 bytes
2:
    cmp x21, x20
    b.hs dtb_done
    ldrb w10, [x21], #1
    cbnz w10, 2b
    add x21, x21, #3
    bic x21, x21, #3
    b dtb_loop

dtb_end_node:
    cmp w23, #2
    b.ne 1f
    mov w24, #0
1:
    cbz w23, dtb_done
    sub w23, w23, #1
    b dtb_loop

dtb_prop:
    add x9, x21, #8
    cmp x9, x20
    b.hi dtb_done
    ldr w27, [x21], #4               // w27 = len (be32)
    rev w27, w27
    ldr w11, [x21], #4               // nameoff (be32)
    rev w11, w11
    add x12, x21, x27                // payload end
    cmp x12, x20
    b.hi dtb_done

    cbz w24, dtb_prop_next           // only inspect /chosen

    add x28, x22, x11                // x28 = property name string
    // Check "atag,videolfb-fb_base_l"
    mov x0, x28
    adr x1, str_fb_base_l
    bl cstr_eq
    cbz w0, 1f
    cmp w27, #4
    b.lo dtb_prop_next
    ldr w0, [x21]
    mov w25, w0                      // try raw LE first
    bl fb_is_valid_ram
    cbnz w0, dtb_prop_next
    rev w0, w25                      // fallback: FDT big-endian u32
    mov w25, w0
    b dtb_prop_next
1:
    // Check "atag,videolfb-fb_base_h"
    mov x0, x28
    adr x1, str_fb_base_h
    bl cstr_eq
    cbz w0, 2f
    cmp w27, #4
    b.lo dtb_prop_next
    ldr w26, [x21]
    b dtb_prop_next
2:
    // Check "atag,videolfb" (tag header + fb_base or raw fb_base)
    mov x0, x28
    adr x1, str_videolfb
    bl cstr_eq
    cbz w0, dtb_prop_next
    cmp w27, #16
    b.lo 3f
    ldr w0, [x21, #8]                // tag_videolfb.fb_base after {size, tag} header
    ldr w1, [x21, #12]
    orr x0, x0, x1, lsl #32
    mov x25, x0
    bl fb_is_valid_ram
    cbnz w0, dtb_done
    mov x25, #0
3:
    cmp w27, #8
    b.lo dtb_prop_next
    ldr w0, [x21]                    // direct struct tag_videolfb.fb_base
    ldr w1, [x21, #4]
    orr x0, x0, x1, lsl #32
    mov x25, x0
    bl fb_is_valid_ram
    cbnz w0, dtb_done
    mov x25, #0
    b dtb_prop_next

dtb_prop_next:
    add x21, x21, x27
    add x21, x21, #3
    bic x21, x21, #3
    b dtb_loop

dtb_done:
    cbz x25, dtb_none
    // Combine high32 if fb_base_l/h were split and high fits cleanly
    lsl x26, x26, #32
    orr x0, x25, x26
    bl fb_is_valid_ram
    cbnz w0, 4f
    mov x0, x25
    bl fb_is_valid_ram
    cbz w0, dtb_none
    mov x0, x25
    b dtb_ret
4:
    lsl x0, x26, #0
    orr x0, x25, x26
    b dtb_ret
dtb_none:
    mov x0, #0
dtb_ret:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_lk_draw_pattern(x0 = fb_base, x1 = width, x2 = height, x3 = stride)
// Draws a high-contrast border + 4 horizontal color bands (white, cyan, red, green)
// and cleans D-cache lines to PoC so OVL0 scanout updates immediately.
.global fb_lk_draw_pattern
.type fb_lk_draw_pattern, @function
fb_lk_draw_pattern:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0                      // x19 = fb_base
    mov x20, x1                      // x20 = width
    mov x21, x2                      // x21 = height
    mov x22, x3                      // x22 = stride (bytes)

    mov x4, #0                       // y = 0
row_loop:
    cmp x4, x21
    b.hs draw_flush
    mul x5, x4, x22
    add x5, x19, x5                  // row pointer

    // Pick band color by y quadrant (high contrast regardless of RGBA vs BGRA)
    lsr x6, x21, #2                  // height / 4
    movz w7, #0xFFFF, lsl #16
    movk w7, #0xFFFF                 // band 0: solid white 0xFFFFFFFF
    cmp x4, x6
    b.lo band_ready
    lsl x8, x6, #1
    movz w7, #0xFF00, lsl #16
    movk w7, #0xFFFF                 // band 1: cyan/yellow 0xFF00FFFF
    cmp x4, x8
    b.lo band_ready
    add x8, x8, x6
    movz w7, #0xFFFF, lsl #16        // band 2: red/blue 0xFFFF0000
    cmp x4, x8
    b.lo band_ready
    movz w7, #0xFF00, lsl #16
    movk w7, #0xFF00                 // band 3: green 0xFF00FF00
band_ready:
    // Top/bottom 8px white border
    cmp x4, #8
    b.lo force_white
    sub x9, x21, #8
    cmp x4, x9
    b.lo fill_row
force_white:
    mov w7, #0xffffffff

fill_row:
    mov x9, #0                       // x = 0
col_loop:
    cmp x9, x20
    b.hs next_row
    mov w10, w7
    cmp x9, #8
    b.lo 1f
    sub x11, x20, #8
    cmp x9, x11
    b.lo 2f
1:
    mov w10, #0xffffffff             // left/right 8px white border
2:
    str w10, [x5, x9, lsl #2]
    add x9, x9, #1
    b col_loop

next_row:
    add x4, x4, #1
    b row_loop

draw_flush:
    mul x9, x21, x22                 // total bytes = height * stride
    add x9, x19, x9                  // end address
    mov x10, x19
    bic x10, x10, #63                // 64-byte cache line aligned
flush_loop:
    cmp x10, x9
    b.hs flush_done
    dc cvac, x10
    add x10, x10, #64
    b flush_loop
flush_done:
    dsb sy

    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_lk_probe() — Log LK DTB + DISP_OVL0 registers and draw test pattern on match.
.global fb_lk_probe
.type fb_lk_probe, @function
fb_lk_probe:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    // 1. Print DTB pointer
    adrp x9, g_dtb_addr
    add x9, x9, :lo12:g_dtb_addr
    ldr x19, [x9]
    adr x0, msg_dtb
    bl uart_puts
    mov x0, x19
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts

    mov x0, x19
    bl fb_lk_find_dtb
    mov x20, x0                      // x20 = DTB fb_base (or 0)
    adrp x9, g_fb_dtb_fb
    add x9, x9, :lo12:g_fb_dtb_fb
    str x20, [x9]
    adr x0, msg_dtb_fb
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts

    // 2. Read active DISP_OVL0 registers via guarded peek32
    movz x24, #0x1400, lsl #16
    movk x24, #0xC000                // OVL0_BASE = 0x1400C000

    add x1, x24, #OVL0_EN
    bl peek32
    mov w21, w0                      // OVL0_EN
    adrp x9, g_fb_ovl_en
    add x9, x9, :lo12:g_fb_ovl_en
    str w21, [x9]

    add x1, x24, #OVL0_L0_SIZE
    bl peek32
    mov w22, w0                      // (h << 16) | w
    adrp x9, g_fb_ovl_size
    add x9, x9, :lo12:g_fb_ovl_size
    str w22, [x9]

    add x1, x24, #OVL0_L0_PITCH
    bl peek32
    mov w23, w0                      // stride (bytes)
    adrp x9, g_fb_ovl_pitch
    add x9, x9, :lo12:g_fb_ovl_pitch
    str w23, [x9]

    add x1, x24, #OVL0_L0_ADDR
    bl peek32
    mov w19, w0                      // OVL0_L0_ADDR (32-bit phys)

    adr x0, msg_ovl
    bl uart_puts
    mov x0, x21
    bl uart_puthex_min
    adr x0, msg_size
    bl uart_puts
    mov x0, x22
    bl uart_puthex_min
    adr x0, msg_pitch
    bl uart_puts
    mov x0, x23
    bl uart_puthex_min
    adr x0, msg_addr
    bl uart_puts
    mov x0, x19
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts

    // 3. Choose active RAM fb_base (prefer OVL0_L0_ADDR, fallback to DTB fb_base)
    mov w24, #1                      // source = OVL0
    mov x0, x19
    bl fb_is_valid_ram
    cbnz w0, 1f
    mov w24, #2                      // source = DTB
    mov x19, x20
    mov x0, x19
    bl fb_is_valid_ram
    cbz w0, fb_probe_done
1:
    adrp x9, g_fb_source
    add x9, x9, :lo12:g_fb_source
    str w24, [x9]
    // Pick sane geometry: prefer OVL0_L0_SIZE/PITCH if populated, else 1440x2560
    ubfx w20, w22, #0, #16           // width
    ubfx w21, w22, #16, #16          // height
    and w22, w23, #0xffff            // stride
    cmp w20, #128
    b.lo fb_use_def
    cmp w20, #2560
    b.hi fb_use_def
    cmp w21, #128
    b.lo fb_use_def
    cmp w21, #3840
    b.hi fb_use_def
    lsl w9, w20, #2
    cmp w22, w9
    b.lo fb_use_def
    b fb_draw_now
fb_use_def:
    mov w20, #FB_DEF_WIDTH
    mov w21, #FB_DEF_HEIGHT
    mov w22, #FB_DEF_STRIDE

fb_draw_now:
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    str x19, [x9]
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    str w20, [x9]
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    str w21, [x9]
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    str w22, [x9]

    adr x0, msg_draw
    bl uart_puts
    mov x0, x19
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts

fb_probe_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_set_mode(x0 = base, x1 = width, x2 = height, x3 = stride)
// Override active framebuffer geometry (used by probe and QEMU unit tests).
.global fb_set_mode
.type fb_set_mode, @function
fb_set_mode:
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    str x0, [x9]
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    str w1, [x9]
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    str w2, [x9]
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    str w3, [x9]
    ret

// fb_info(x0 = out_struct_or_0) -> x0 = base, x1 = width, x2 = height, x3 = stride
// If x0 != 0 writes { u64 base, u32 width, u32 height, u32 stride, u32 fmt(1=RGBA8888) }.
.global fb_info
.type fb_info, @function
fb_info:
    mov x9, x0
    adrp x10, g_fb_base
    add x10, x10, :lo12:g_fb_base
    ldr x0, [x10]
    adrp x10, g_fb_width
    add x10, x10, :lo12:g_fb_width
    ldr w1, [x10]
    adrp x10, g_fb_height
    add x10, x10, :lo12:g_fb_height
    ldr w2, [x10]
    adrp x10, g_fb_stride
    add x10, x10, :lo12:g_fb_stride
    ldr w3, [x10]
    cbz x9, 1f
    str x0, [x9, #0]
    str w1, [x9, #8]
    str w2, [x9, #12]
    str w3, [x9, #16]
    mov w10, #1                      // fmt = 1 (RGBA8888 little-endian)
    str w10, [x9, #20]
1:
    ret

// fb_pixel(x0 = x, x1 = y, w2 = rgba) — clipped 32-bpp pixel write
.global fb_pixel
.type fb_pixel, @function
fb_pixel:
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x10, [x9]
    cbz x10, 1f
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w11, [x9]
    cmp x0, x11
    b.hs 1f
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w12, [x9]
    cmp x1, x12
    b.hs 1f
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w13, [x9]
    mul x11, x1, x13
    add x10, x10, x11
    str w2, [x10, x0, lsl #2]
1:
    ret

// fb_rect(x0 = x, x1 = y, x2 = w, x3 = h, w4 = rgba) — clipped solid rectangle
.global fb_rect
.type fb_rect, @function
fb_rect:
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x10, [x9]                    // x10 = fb_base
    cbz x10, rect_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w11, [x9]                    // x11 = fb_width
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w12, [x9]                    // x12 = fb_height
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w13, [x9]                    // x13 = stride

    // Clamp against screen bounds (unsigned bounds: offscreen if x >= fb_width or y >= fb_height)
    cmp x0, x11
    b.hs rect_done
    cmp x1, x12
    b.hs rect_done
    cbz x2, rect_done
    cbz x3, rect_done

    sub x14, x11, x0                 // max_w = fb_width - x
    cmp x2, x14
    csel x2, x2, x14, lo
    sub x14, x12, x1                 // max_h = fb_height - y
    cmp x3, x14
    csel x3, x3, x14, lo

    mul x14, x1, x13
    add x10, x10, x14
    add x10, x10, x0, lsl #2         // x10 = top-left pixel ptr
    lsl x14, x2, #2                  // row byte span (not used if walking x15)

rect_row:
    mov x15, #0
rect_col:
    cmp x15, x2
    b.hs rect_next_row
    str w4, [x10, x15, lsl #2]
    add x15, x15, #1
    b rect_col
rect_next_row:
    add x10, x10, x13
    subs x3, x3, #1
    b.ne rect_row
rect_done:
    ret

// fb_clear(w0 = rgba) — fill the active framebuffer with solid color
.global fb_clear
.type fb_clear, @function
fb_clear:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w4, w0
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w2, [x9]
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w3, [x9]
    mov x0, #0
    mov x1, #0
    bl fb_rect
    ldp x29, x30, [sp], #16
    ret

// fb_rect_outline(x0 = x, x1 = y, x2 = w, x3 = h, w4 = thick, w5 = rgba)
.global fb_rect_outline
.type fb_rect_outline, @function
fb_rect_outline:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                      // x
    mov x20, x1                      // y
    mov x21, x2                      // w
    mov x22, x3                      // h
    mov w23, w4                      // thick
    mov w24, w5                      // color
    cbz w23, 1f
    // Top bar: (x, y, w, thick)
    mov x3, x23
    mov w4, w24
    bl fb_rect
    // Bottom bar: (x, y + h - thick, w, thick)
    mov x0, x19
    add x1, x20, x22
    sub x1, x1, x23
    mov x2, x21
    mov x3, x23
    mov w4, w24
    bl fb_rect
    // Left bar: (x, y, thick, h)
    mov x0, x19
    mov x1, x20
    mov x2, x23
    mov x3, x22
    mov w4, w24
    bl fb_rect
    // Right bar: (x + w - thick, y, thick, h)
    add x0, x19, x21
    sub x0, x0, x23
    mov x1, x20
    mov x2, x23
    mov x3, x22
    mov w4, w24
    bl fb_rect
1:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_flush() — clean D-cache to PoC across framebuffer and trigger MT6795 DSI0 scanout.
.global fb_flush
.type fb_flush, @function
fb_flush:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x10, [x9]
    cbz x10, 9f
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w11, [x9]
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w12, [x9]
    mul x11, x11, x12
    add x11, x10, x11
    bic x10, x10, #63
1:
    cmp x10, x11
    b.hs 2f
    dc cvac, x10
    add x10, x10, #64
    b 1b
2:
    dsb sy
#ifdef PLATFORM_MT6795
    bl fb_hw_trigger
#endif
9:
    ldp x29, x30, [sp], #16
    ret

// fb_hw_trigger() — pulse MM_MUTEX0 / OVL0_TRIG / DSI0 CMD_MODE refresh on MT6795.
.type fb_hw_trigger, @function
fb_hw_trigger:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x24, x25, [sp, #-16]!

    movz x24, #0x1402, lsl #16       // MM_MUTEX_BASE = 0x14020000
    add x1, x24, #0x020              // DISP_REG_CONFIG_MUTEX0_EN
    bl peek32
    adrp x9, g_fault_status
    add x9, x9, :lo12:g_fault_status
    ldr x9, [x9]
    cbnz x9, 10f
    mov w10, #1
    str w10, [x24, #0x020]           // MUTEX0_EN = 1
10:
    movz x24, #0x1400, lsl #16
    movk x24, #0xC000                // OVL0_BASE = 0x1400C000
    add x1, x24, #OVL0_EN
    bl peek32
    tst w0, #1
    b.eq 11f
    mov w10, #1
    str w10, [x24, #0x010]           // DISP_REG_OVL_TRIG = 1
11:
    movz x24, #0x1401, lsl #16
    movk x24, #0xB000                // DSI0_BASE = 0x1401B000
    add x1, x24, #0x014              // DSI_MODE_CTRL
    bl peek32
    adrp x9, g_fault_status
    add x9, x9, :lo12:g_fault_status
    ldr x9, [x9]
    cbnz x9, fb_trig_done

    tst w0, #3                       // MODE == 0 -> DSI_CMD_MODE
    b.ne fb_dsi_start

    mov w10, #0x10000
fb_wait_dsi:
    ldr w11, [x24, #0x00C]
    tbz w11, #31, fb_dsi_cmdq
    subs w10, w10, #1
    b.ne fb_wait_dsi
fb_dsi_cmdq:
    movz w11, #0x002c, lsl #16
    movk w11, #0x3909                // DCS Write_Memory_Start (0x2C) packet
    str w11, [x24, #0x200]           // DSI_CMDQ[0]
    mov w11, #1
    str w11, [x24, #0x060]           // DSI_CMDQ_SIZE = 1
fb_dsi_start:
    str wzr, [x24, #0x000]           // DSI_START = 0
    mov w11, #1
    str w11, [x24, #0x000]           // DSI_START = 1
    dsb sy

fb_trig_done:
    ldp x24, x25, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
str_chosen:     .asciz "chosen"
str_fb_base_l:  .asciz "atag,videolfb-fb_base_l"
str_fb_base_h:  .asciz "atag,videolfb-fb_base_h"
str_videolfb:   .asciz "atag,videolfb"
msg_dtb:        .asciz "FB: dtb=0x"
msg_dtb_fb:     .asciz "FB: dtb_fb=0x"
msg_ovl:        .asciz "FB: ovl_en=0x"
msg_size:       .asciz " size=0x"
msg_pitch:      .asciz " pitch=0x"
msg_addr:       .asciz " l0_addr=0x"
msg_draw:       .asciz "FB: active base=0x"
msg_crlf:       .asciz "\r\n"
