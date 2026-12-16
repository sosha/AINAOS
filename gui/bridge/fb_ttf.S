// gui/bridge/fb_ttf.S — TrueType outline rasterizer (AINAOS-native port).
//
// Clean-room AArch64 assembly reimplementation of the libschrift
// algorithm (ISC License, © 2019-2022 Thomas Oltmann and contributors;
// see https://github.com/tomolt/libschrift). Structure mirrors the
// original: SFNT table lookup, cmap format 4/6/12, simple+compound
// glyf outlines, quadratic Bézier subdivision (area2 <= 2.0 flatness),
// signed-coverage scanline rasterization, 8-bit alpha post-process.
// Written to produce byte-identical alpha to the C original for the
// same font/size (IEEE double ops in the original order, no FMA).
//
// AINAOS adaptations (no malloc, no libc, kernel-resident):
//   * single resident face in BSS state (ttf_load), loaded lazily;
//   * all scratch in fixed BSS arenas with hard caps (overflow → -1);
//   * table offsets cached at load (schrift rescans the directory);
//   * kerning fmt0 binary search inline (no bsearch callback);
//   * metrics exported as globals (g_ttf_*) for the fw blitters in
//     fb_font_hal.S, which keep their public APIs/layout geometry.
//
// Public entry points:
//   fb_ttf_load(x0 = mem, x1 = size) -> x0 = 0 ok / -1 bad font
//   fb_ttf_render(w0 = codepoint, w1 = pixel_size (em px),
//                 x2 = img buffer, x3 = img capacity bytes)
//       -> x0 = 0 ok / -1 error; sets g_ttf_advance (double px),
//          g_ttf_bearing (int px, may be negative), g_ttf_top
//          (int px above baseline), g_ttf_w / g_ttf_h (image extents).
//          Image is tightly packed rows of w bytes, alpha 0..255.
//   fb_ttf_kern(w0 = left glyph, w1 = right glyph, w2 = pixel_size)
//       -> d0 = kern advance shift in px (0 when no kern table/pair)
//   ttf_blit_alpha(x0 = dstx, x1 = dsty, x2 = img, w3 = w, w4 = h,
//                  w5 = fg, w6 = bg) — fg/bg blend like font_blit
//          (bg == 0: blend over destination, skip alpha 0).

// ---- caps ---------------------------------------------------------------
.equ TTF_MAX_POINTS, 2048
.equ TTF_MAX_CURVES, 1024
.equ TTF_MAX_LINES,  8192
.equ TTF_MAX_IMG,    256            // max glyph image w/h in px
.equ TTF_MAX_EM,     256            // max pixel_size accepted

// ---- font state ---------------------------------------------------------
.section .rodata
.balign 8
tf_16384:    .double 16384.0
tf_255:      .double 255.0
tf_100:      .double 100.0
.global tf_1000
tf_1000:     .double 1000.0
msg_Lhhea:   .asciz "Lhhea "
msg_Ltab:    .asciz "Ltab="
msg_Lseg:    .asciz "Lseg="
msg_Lmem:    .asciz "Lmem="
msg_Ltabarg: .asciz "Ltabarg="
msg_Lsrch:   .asciz "Lsrch="
msg_Lmid:    .asciz "Lmid="
msg_Ldl:     .asciz "Ldl="
msg_Loob:    .asciz "Loob px/py/ox/oy/gx/gy/ns/step="
msg_Ldec:    .asciz "Ldec="
msg_Lpt:     .asciz "Lpt="
msg_Lpt2:    .asciz "Lpt2="
msg_Lpt3:    .asciz "Lpt3="
msg_Lpt0:    .asciz "Lpt0="
msg_Lmid0:   .asciz "Lmid0 ia/ib="
msg_Lpre:    .asciz "Lpre="
msg_Lbadline: .asciz "Lbadline="
msg_Loff:    .asciz "Loff="
msg_Lnp:     .asciz "Lnp="
msg_Lfl:     .asciz "Lfl "
msg_Lpts:    .asciz "Lpts "
msg_Ldc:     .asciz "Ldc "
msg_Lend0:   .asciz "Lend0="
msg_Lcnt:    .asciz "Lcnt="
msg_Lclipmax: .asciz "Lclipmax="
msg_Lbig:    .asciz "Lbig i/y="
msg_Lso:     .asciz "Lso "
msg_Lsafe:   .asciz "Lsafe "
msg_Lnc:     .asciz "Lnc="
msg_Lnl:     .asciz "\r\n"
msg_Lsp:     .asciz " "
msg_Lcmap:   .asciz "Lcmap "

.section .bss
.balign 8
.global g_ttf_loaded
g_ttf_loaded:    .skip 8            // 1 after successful fb_ttf_load
.global g_ttf_mem
g_ttf_mem:       .skip 8            // font memory base
g_ttf_size:      .skip 4            // font size (bytes)
g_ttf_upem:      .skip 4            // unitsPerEm
g_ttf_locafmt:   .skip 4            // 0 = short loca, else long
g_ttf_numhmtx:   .skip 4            // numberOfHMetrics
.global g_ttf_tab_cmap
g_ttf_tab_cmap:  .skip 4
.global g_ttf_tab_glyf
g_ttf_tab_glyf:  .skip 4
.global g_ttf_tab_loca
g_ttf_tab_loca:  .skip 4
.global g_ttf_tab_hmtx
g_ttf_tab_hmtx:  .skip 4
.global g_ttf_tab_kern
g_ttf_tab_kern:  .skip 4            // 0xFFFFFFFF when absent
// outline scratch (fixed arenas; counts double as capacities)
ttf_num_points:  .skip 4
ttf_num_curves:  .skip 4
ttf_num_lines:   .skip 4
ttf_pad0:        .skip 4

// ---- metrics globals (set by fb_ttf_render; zero-initialised .bss) -------
.global g_ttf_advance
g_ttf_advance:   .skip 8            // double, advance px at last render
.global g_ttf_bearing
g_ttf_bearing:   .skip 4            // int, left side bearing px (floor)
.global g_ttf_top
g_ttf_top:       .skip 4            // int, bbox top above baseline px
.global g_ttf_w
g_ttf_w:         .skip 4            // rendered image width px
.global g_ttf_h
g_ttf_h:         .skip 4            // rendered image height px

// ---- scratch arenas ------------------------------------------------------
// Placed in .ttfscratch (after .bss in linker.ld) so the ~1.2 MB of
// buffers cannot push other files' .bss symbols out of ADR range.
// Not zero-initialised: every byte is written before it is read
// (cells are memset per render; img is fully overwritten by
// post_process for w*h; points/flags rewritten per glyph).
.section .ttfscratch,"aw"
.balign 8
ttf_points:      .skip (TTF_MAX_POINTS * 16)   // {double x, double y}
ttf_curves:      .skip (TTF_MAX_CURVES * 8)    // {u16 beg,end,ctrl,pad}
ttf_lines:       .skip (TTF_MAX_LINES * 4)     // {u16 beg,end}
ttf_flags:       .skip TTF_MAX_POINTS          // simple-outline flags
ttf_cells:       .skip (TTF_MAX_IMG * TTF_MAX_IMG * 16)  // {double area,cover}
.global ttf_img
ttf_img:         .skip (TTF_MAX_IMG * TTF_MAX_IMG)       // alpha output

.section .text
.align 4

// ---- safe readers (leaf; clobber x9-x11 only) ---------------------------
// ttf_safe(w0 = offset, w1 = margin) -> w0 = 1 safe / 0 unsafe
.type ttf_safe, @function
ttf_safe:
    adrp x9, g_ttf_size
    add x9, x9, :lo12:g_ttf_size
    ldr w9, [x9]
    cmp w0, w9
    b.hi 1f
    sub w9, w9, w0
    cmp w9, w1
    b.lo 1f
    mov w0, #1
    ret
1:
    mov w0, wzr
    ret

// ttf_u8(w0 = off) -> w0 = byte
.type ttf_u8, @function
ttf_u8:
    adrp x9, g_ttf_mem
    add x9, x9, :lo12:g_ttf_mem
    ldr x9, [x9]
    ldrb w0, [x9, w0, uxtw]
    ret

// ttf_u16(w0 = off) -> w0 = big-endian u16
.type ttf_u16, @function
ttf_u16:
    adrp x9, g_ttf_mem
    add x9, x9, :lo12:g_ttf_mem
    ldr x9, [x9]
    mov x10, x0
    ldrb w11, [x9, x10]
    add x10, x10, #1
    ldrb w12, [x9, x10]
    orr w0, w12, w11, lsl #8
    ret

// ttf_i16(w0 = off) -> x0 = sign-extended i16
.type ttf_i16, @function
ttf_i16:
    str x30, [sp, #-16]!
    bl ttf_u16
    sxth x0, w0
    ldr x30, [sp], #16
    ret

// ttf_u32(w0 = off) -> w0 = big-endian u32
.type ttf_u32, @function
ttf_u32:
    adrp x9, g_ttf_mem
    add x9, x9, :lo12:g_ttf_mem
    ldr x9, [x9]
    mov x10, x0
    ldrb w12, [x9, x10]              // b0
    add x10, x10, #1
    ldrb w11, [x9, x10]
    lsl w12, w12, #8
    orr w12, w12, w11
    add x10, x10, #1
    ldrb w11, [x9, x10]
    lsl w12, w12, #8
    orr w12, w12, w11
    add x10, x10, #1
    ldrb w11, [x9, x10]
    lsl w12, w12, #8
    orr w0, w12, w11
    ret

// ttf_table(w0 = tag word as loaded LE from file bytes) -> x0 = offset / -1
// Linear directory scan (schrift uses bsearch; directory is small).
.global ttf_table
.type ttf_table, @function
ttf_table:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov w19, w0
    mov w0, #4
    mov w1, #8
    bl ttf_safe
    cbz w0, tt_fail
    mov w0, #4
    bl ttf_u16
    mov w20, w0                     // numTables
    mov w0, #12
    mov x1, x20
    lsl x1, x1, #4                  // numTables*16
    mov w1, w1
    bl ttf_safe
    cbz w0, tt_fail
    mov x21, #12                     // entry offset (survives u32 calls)
tt_scan:
    cbz w20, tt_fail
    // Raw word load: tag bytes compare as LE-loaded word (like memcmp).
    adrp x10, g_ttf_mem
    add x10, x10, :lo12:g_ttf_mem
    ldr x10, [x10]
    ldr w10, [x10, x21]
    cmp w10, w19
    b.eq tt_found
    add x21, x21, #16
    sub w20, w20, #1
    b tt_scan
tt_found:
    add w0, w21, #8
    bl ttf_u32
    b tt_ret
tt_fail:
    mov x0, #-1
tt_ret:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ---- floor/ceil for double -> int (frintm/frintp; exact) ----------------
// ttf_floor(d0) -> w0 ; ttf_ceil(d0) -> w0. Leaf.
.type ttf_floor, @function
ttf_floor:
    frintm d0, d0
    fcvtzs w0, d0
    ret
.type ttf_ceil, @function
ttf_ceil:
    frintp d0, d0
    fcvtzs w0, d0
    ret

// ---- fb_ttf_load(x0 = mem, x1 = size) -> x0 = 0 / -1 ---------------------
.global fb_ttf_load
.type fb_ttf_load, @function
fb_ttf_load:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                     // mem
    mov x20, x1                     // size
    cbz x19, ttld_fail
    cmp x20, #12
    b.lo ttld_fail
    mov x9, #1
    lsl x9, x9, #32
    cmp x20, x9
    b.hs ttld_fail                  // offsets are u32
    adrp x9, g_ttf_mem
    add x9, x9, :lo12:g_ttf_mem
    str x19, [x9]
    adrp x9, g_ttf_size
    add x9, x9, :lo12:g_ttf_size
    str w20, [x9]
    // scalerType magic: 0x00010000 or 'true' (0x74727565)
    mov w0, wzr
    bl ttf_u32
    mov w21, w0
    mov w9, #0x7565
    movk w9, #0x7472, lsl #16       // 'true' BE value 0x74727565
    cmp w21, w9
    b.eq ttld_magic_ok
    cmp w21, #0x10000
    b.eq ttld_magic_ok
    b ttld_fail
ttld_magic_ok:
    // head: unitsPerEm @+18, indexToLocFormat(i16) @+50
    movz w0, #0x6568
    movk w0, #0x6461, lsl #16       // 'head' as LE-loaded word 0x64616568
    bl ttf_table
    mov x21, x0
    cmn x21, #1
    b.eq ttld_fail
    mov x21, x21
    add w0, w21, #18
    mov w1, #2
    bl ttf_safe
    cbz w0, ttld_fail
    add w0, w21, #18
    bl ttf_u16
    adrp x9, g_ttf_upem
    add x9, x9, :lo12:g_ttf_upem
    str w0, [x9]
    cbz w0, ttld_fail
    add w0, w21, #50
    mov w1, #2
    bl ttf_safe
    cbz w0, ttld_fail
    add w0, w21, #50
    bl ttf_i16
    adrp x9, g_ttf_locafmt
    add x9, x9, :lo12:g_ttf_locafmt
    str w0, [x9]
    // hhea: numberOfHMetrics @+34
    movz w0, #0x6868
    movk w0, #0x6165, lsl #16       // 'hhea' 0x61656868
    bl ttf_table
    cmn x0, #1
    b.eq ttld_fail
    mov x21, x0
    add w0, w21, #34
    mov w1, #2
    bl ttf_safe
    cbz w0, ttld_fail
    add w0, w21, #34
    bl ttf_u16
    adrp x9, g_ttf_numhmtx
    add x9, x9, :lo12:g_ttf_numhmtx
    str w0, [x9]
    adrp x0, msg_Lhhea
    add x0, x0, :lo12:msg_Lhhea
    stp x29, x30, [sp, #-16]!
    bl uart_puts
    ldp x29, x30, [sp], #16
    // cache cmap/glyf/loca/hmtx offsets (required), kern (optional)
    movz w0, #0x6d63
    movk w0, #0x7061, lsl #16       // 'cmap'
    bl ttf_table
    cmn x0, #1
    b.eq ttld_fail
    adrp x9, g_ttf_tab_cmap
    add x9, x9, :lo12:g_ttf_tab_cmap
    str w0, [x9]
    adrp x0, msg_Lcmap
    add x0, x0, :lo12:msg_Lcmap
    stp x29, x30, [sp, #-16]!
    bl uart_puts
    ldp x29, x30, [sp], #16
    movz w0, #0x6c67
    movk w0, #0x6679, lsl #16       // 'glyf' 0x66796c67
    bl ttf_table
    cmn x0, #1
    b.eq ttld_fail
    adrp x9, g_ttf_tab_glyf
    add x9, x9, :lo12:g_ttf_tab_glyf
    str w0, [x9]
    movz w0, #0x6f6c
    movk w0, #0x6163, lsl #16       // 'loca' 0x61636f6c
    bl ttf_table
    cmn x0, #1
    b.eq ttld_fail
    adrp x9, g_ttf_tab_loca
    add x9, x9, :lo12:g_ttf_tab_loca
    str w0, [x9]
    movz w0, #0x6d68
    movk w0, #0x7874, lsl #16       // 'hmtx' 0x78746d68
    bl ttf_table
    cmn x0, #1
    b.eq ttld_fail
    adrp x9, g_ttf_tab_hmtx
    add x9, x9, :lo12:g_ttf_tab_hmtx
    str w0, [x9]
    movz w0, #0x656b
    movk w0, #0x6e72, lsl #16       // 'kern' 0x6e72656b
    bl ttf_table
    adrp x9, g_ttf_tab_kern
    add x9, x9, :lo12:g_ttf_tab_kern
    str w0, [x9]                    // -1 when absent
    adrp x9, g_ttf_loaded
    add x9, x9, :lo12:g_ttf_loaded
    mov x10, #1
    str x10, [x9]
    mov x0, xzr
    b ttld_ret
ttld_fail:
    mov x0, #-1
ttld_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ---- cmap ---------------------------------------------------------------
// ttf_cmap4(w0 = table (subtable+6), w1 = charCode) -> x0 = glyph / -1
.type ttf_cmap4, @function
ttf_cmap4:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    cmp w1, #0x10000
    b.hs cmap4_zero
    mov w20, w1                      // shortCode
    mov w19, w0                      // table
    adr x0, msg_Lmem
    bl uart_puts
    adrp x9, g_ttf_mem
    add x9, x9, :lo12:g_ttf_mem
    ldr x0, [x9]
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    adr x0, msg_Ltabarg
    bl uart_puts
    mov x0, x19
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov w0, w19
    mov w1, #8
    bl ttf_safe
    cbz w0, cmap4_err
    mov w0, w19
    bl ttf_u16
    mov w21, w0                      // segCountX2
    adr x0, msg_Lseg
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    tst w21, #1
    b.ne cmap4_err
    cbz w21, cmap4_err
    add w22, w19, #8                 // endCodes
    add w23, w22, w21
    add w23, w23, #2                 // startCodes
    add w24, w23, w21                // idDeltas
    add w25, w24, w21                // idRangeOffsets
    mov w0, w25
    mov w1, w21
    bl ttf_safe
    cbz w0, cmap4_err
    // csearch endCodes for first entry >= shortCode (u16 BE compare)
    lsr w26, w21, #1                 // segCount
    mov w27, wzr                     // low
    sub w28, w26, #1                 // high
c4_search:
    cmp w27, w28
    b.eq c4_found
    add w26, w27, w28
    lsr w26, w26, #1                   // mid (kept in w26: u16 clobbers x9-x12)
    mov w0, w22
    add w0, w0, w26, lsl #1
    bl ttf_u16
    cmp w20, w0
    b.hi c4_lo_up
    mov w28, w26
    b c4_search
c4_lo_up:
    add w27, w26, #1
    b c4_search
c4_found:
    lsl w28, w27, #1                 // segIdxX2 (survives u16 calls)
    adr x0, msg_Lmid
    bl uart_puts
    mov x0, x27
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov w0, w23
    add w0, w0, w28
    bl ttf_u16                       // startCode
    cmp w0, w20
    b.hi cmap4_zero                  // startCode > shortCode: not found
    mov w26, w0                      // startCode
    mov w0, w24
    add w0, w0, w28
    bl ttf_u16                       // idDelta
    mov w27, w0
    mov w0, w25
    add w0, w0, w28
    bl ttf_u16                       // idRangeOffset
    cbz w0, cmap4_delta
    mov w9, w0                       // idRangeOffset (scratch, used now)
    mov w0, w25
    add w0, w0, w28
    add w0, w0, w9
    sub w9, w20, w26
    add w0, w0, w9, lsl #1           // idOffset
    mov w1, #2
    str w0, [sp, #-16]!
    bl ttf_safe
    cbz w0, cmap4_err_pop
    ldr w0, [sp], #16
    bl ttf_u16                       // id
    cbz w0, cmap4_zero
    add w0, w0, w27
    and w0, w0, #0xFFFF
    b cmap4_ret
cmap4_delta:
    add w0, w20, w27
    and w0, w0, #0xFFFF
    b cmap4_ret
cmap4_zero:
    mov x0, xzr
    b cmap4_ret
cmap4_err_pop:
    add sp, sp, #16
cmap4_err:
    mov x0, #-1
cmap4_ret:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_cmap6(w0 = table (subtable+6), w1 = charCode) -> x0 = glyph / -1
.type ttf_cmap6, @function
ttf_cmap6:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    cmp w1, #0x10000
    b.hs cmap6_zero
    mov w19, w0                      // table
    mov w20, w1                      // charCode
    mov w0, w19
    mov w1, #4
    bl ttf_safe
    cbz w0, cmap6_err
    mov w0, w19
    bl ttf_u16
    mov w21, w0                      // firstCode
    add w0, w19, #2
    bl ttf_u16
    mov w22, w0                      // entryCount
    mov w0, w19
    mov w1, w22, lsl #1
    add w1, w1, #4
    bl ttf_safe
    cbz w0, cmap6_err
    sub w9, w20, w21                 // cp-first (huge when cp<first)
    cmp w9, w22
    b.hs cmap6_err
    mov w0, w19
    add w0, w0, #4
    add w0, w0, w9, lsl #1
    bl ttf_u16
    b cmap6_ret
cmap6_zero:
    mov x0, xzr
    b cmap6_ret
cmap6_err:
    mov x0, #-1
cmap6_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_cmap12(w0 = table, w1 = charCode) -> x0 = glyph / -1
.type ttf_cmap12, @function
ttf_cmap12:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov w19, w0                      // table
    mov w20, w1                      // charCode
    mov w0, w19
    mov w1, #16
    bl ttf_safe
    cbz w0, cmap12_err
    mov w0, w19
    add w0, w0, #4
    bl ttf_u32
    mov w21, w0                      // len
    cmp w21, #16
    b.lo cmap12_err
    mov w0, w19
    mov w1, w21
    bl ttf_safe
    cbz w0, cmap12_err
    mov w0, w19
    add w0, w0, #12
    bl ttf_u32
    mov w22, w0                      // numEntries
    mov w9, w21
    sub w9, w9, #16
    mov w10, #12
    udiv w9, w9, w10                 // (len-16)/12
    cmp w22, w9
    b.hi cmap12_err
    mov w23, wzr                     // i
c12_loop:
    cmp w23, w22
    b.hs c12_notfound
    mov x10, #12
    mul x10, x23, x10
    add x10, x10, #16                // entry rel offset
    mov w0, w19
    add w0, w0, w10
    bl ttf_u32                       // firstCode
    mov w24, w0
    cmp w20, w24
    b.lo c12_next
    mov w0, w19
    add w0, w0, w10
    add w0, w0, #4
    bl ttf_u32                       // lastCode
    cmp w20, w0
    b.hi c12_next
    mov w0, w19
    add w0, w0, w10
    add w0, w0, #8
    bl ttf_u32                       // glyphOffset
    sub w9, w20, w24
    add w0, w0, w9                   // glyph = glyphOffset + (cp-first)
    b cmap12_ret
c12_next:
    add w23, w23, #1
    b c12_loop
c12_notfound:
    mov x0, xzr
    b cmap12_ret
cmap12_err:
    mov x0, #-1
cmap12_ret:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_ttf_lookup(w0 = codepoint) -> x0 = glyph id / -1
.global fb_ttf_lookup
.type fb_ttf_lookup, @function
fb_ttf_lookup:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov w19, w0                      // charCode
    bl fb_ttf_lazy                   // load embedded font on first use
    cmn x0, #1
    b.eq lk_err
    adrp x9, g_ttf_loaded
    add x9, x9, :lo12:g_ttf_loaded
    ldr x9, [x9]
    cbz x9, lk_err
    adrp x9, g_ttf_tab_cmap
    add x9, x9, :lo12:g_ttf_tab_cmap
    ldr w20, [x9]                    // cmap
    mov w0, w20
    mov w1, #4
    bl ttf_safe
    cbz w0, lk_err
    add w0, w20, #2
    bl ttf_u16
    mov w21, w0                      // numEntries
    mov w0, w20
    mov w1, w21, lsl #3
    add w1, w1, #4
    bl ttf_safe
    cbz w0, lk_err
    mov w22, wzr                     // idx pass1
lk_p1:
    cmp w22, w21
    b.hs lk_p2
    mov x10, #8
    mul x10, x22, x10
    add w10, w10, #4
    mov w0, w20
    add w0, w0, w10
    bl ttf_u16                       // platformID
    mov x10, #8
    mul x10, x22, x10
    add w9, w10, #6
    mov w1, w0
    mov w0, w20
    add w0, w0, w9
    stp x20, x21, [sp, #-16]!
    str w1, [sp, #-16]!
    bl ttf_u16                       // encodingID
    ldr w1, [sp], #16
    ldp x20, x21, [sp], #16
    mov x10, #64
    mul x10, x1, x10
    add x10, x10, x0                 // type = plat*64+enc
    cmp x10, #4
    b.eq lk_full
    cmp x10, #202
    b.eq lk_full
    add w22, w22, #1
    b lk_p1
lk_full:
    mov x10, #8
    mul x10, x22, x10
    add w9, w10, #8
    mov w0, w20
    add w0, w0, w9
    bl ttf_u32                       // subtable offset
    add w20, w20, w0                 // table (w20 reused carefully below)
    mov w0, w20
    mov w1, #8
    bl ttf_safe
    cbz w0, lk_err
    mov w0, w20
    bl ttf_u16
    cmp w0, #12
    b.ne lk_err
    mov w0, w20
    mov w1, w19
    bl ttf_cmap12
    b lk_ret
lk_p2:
    mov w22, wzr
lk_p2_loop:
    cmp w22, w21
    b.hs lk_err
    mov x10, #8
    mul x10, x22, x10
    add w10, w10, #4
    mov w0, w20
    add w0, w0, w10
    bl ttf_u16
    mov x10, #8
    mul x10, x22, x10
    add w9, w10, #6
    mov w1, w0
    mov w0, w20
    add w0, w0, w9
    stp x20, x21, [sp, #-16]!
    str w1, [sp, #-16]!
    bl ttf_u16
    ldr w1, [sp], #16
    ldp x20, x21, [sp], #16
    mov x10, #64
    mul x10, x1, x10
    add x10, x10, x0
    cmp x10, #3
    b.eq lk_bmp
    cmp x10, #193
    b.eq lk_bmp
    add w22, w22, #1
    b lk_p2_loop
lk_bmp:
    mov x10, #8
    mul x10, x22, x10
    add w9, w10, #8
    mov w0, w20
    add w0, w0, w9
    bl ttf_u32
    add w20, w20, w0
    mov w0, w20
    mov w1, #6
    bl ttf_safe
    cbz w0, lk_err
    mov w0, w20
    bl ttf_u16
    cmp w0, #4
    b.eq lk_fmt4
    cmp w0, #6
    b.eq lk_fmt6
    b lk_err
lk_fmt4:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    adr x0, msg_Ltab
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    add w0, w20, #6
    mov w1, w19
    bl ttf_cmap4
    b lk_ret
lk_fmt6:
    add w0, w20, #6
    mov w1, w19
    bl ttf_cmap6
lk_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
lk_err:
    mov x0, #-1
    b lk_ret

// ttf_hor_metrics(w0 = glyph) -> x0 = advance (u32) / -1, x1 = lsb (sx)
.type ttf_hor_metrics, @function
ttf_hor_metrics:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov w19, w0
    adrp x9, g_ttf_tab_hmtx
    add x9, x9, :lo12:g_ttf_tab_hmtx
    ldr w20, [x9]                    // hmtx
    adrp x9, g_ttf_numhmtx
    add x9, x9, :lo12:g_ttf_numhmtx
    ldr w9, [x9]
    cmp w19, w9
    b.lo hm_long
    mov w21, w20
    mov x10, #4
    mul x10, x9, x10
    add w21, w21, w10                // boundary = hmtx + 4*numLong
    cmp w21, #4
    b.lo hm_err
    sub w0, w21, #4
    mov w1, #4
    bl ttf_safe
    cbz w0, hm_err
    sub w0, w21, #4
    bl ttf_u16
    mov x20, x0                      // advance
    sub w9, w19, w9
    mov w22, w9                      // delta = glyph - numLong (saved)
    mov w0, w21
    add w0, w0, w22, lsl #1
    mov w1, #2
    bl ttf_safe
    cbz w0, hm_err
    mov w0, w21
    add w0, w0, w22, lsl #1
    bl ttf_i16
    mov x1, x0
    mov x0, x20
    b hm_ret
hm_long:
    mov w0, w20
    add w0, w0, w19, lsl #2
    mov w1, #4
    bl ttf_safe
    cbz w0, hm_err
    mov w0, w20
    add w0, w0, w19, lsl #2
    bl ttf_u16
    mov x21, x0                      // advance (hmtx base stays in x20)
    mov w0, w20
    add w0, w0, w19, lsl #2
    add w0, w0, #2
    bl ttf_i16
    mov x1, x0
    mov x0, x21
    b hm_ret
hm_err:
    mov x0, #-1
    mov x1, xzr
hm_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_outline_offset(w0 = glyph) -> x0 = offset / 0 empty / -1 error
.type ttf_outline_offset, @function
ttf_outline_offset:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov w19, w0
    adrp x9, g_ttf_locafmt
    add x9, x9, :lo12:g_ttf_locafmt
    ldr w9, [x9]
    adrp x10, g_ttf_tab_loca
    add x10, x10, :lo12:g_ttf_tab_loca
    ldr w20, [x10]                   // loca
    cbnz w9, oo_long
    mov w0, w20
    add w0, w0, w19, lsl #1
    mov w1, #4
    str w0, [sp, #-16]!
    bl ttf_safe
    cbz w0, oo_err_pop
    ldr w0, [sp], #16
    bl ttf_u16
    lsl w21, w0, #1                  // this
    mov w0, w20
    add w0, w0, w19, lsl #1
    add w0, w0, #2
    bl ttf_u16
    lsl w22, w0, #1                  // next
    b oo_done
oo_long:
    mov w0, w20
    add w0, w0, w19, lsl #2
    mov w1, #8
    str w0, [sp, #-16]!
    bl ttf_safe
    cbz w0, oo_err_pop
    ldr w0, [sp], #16
    bl ttf_u32
    mov w21, w0
    mov w0, w20
    add w0, w0, w19, lsl #2
    add w0, w0, #4
    bl ttf_u32
    mov w22, w0
oo_done:
    cmp w21, w22
    b.ne oo_nonempty
    mov x0, xzr
    b oo_ret
oo_nonempty:
    adrp x9, g_ttf_tab_glyf
    add x9, x9, :lo12:g_ttf_tab_glyf
    ldr w9, [x9]
    add w0, w9, w21
    b oo_ret
oo_err_pop:
    add sp, sp, #16
oo_err:
    mov x0, #-1
oo_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_bbox(w0 = outline off, d0 = sx, d1 = sy, x1 = out[4] i32)
//   -> w0 = 0 ok / -1 error. out = {xmin,ymin,xmax,ymax} scaled floor/ceil.
.type ttf_bbox, @function
ttf_bbox:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, xzr, [sp, #-16]!
    mov w19, w0
    mov x20, x1
    fmov d2, d0                      // sx
    fmov d3, d1                      // sy
    mov w0, w19
    mov w1, #10
    bl ttf_safe
    cbz w0, bb_err
    add w0, w19, #2
    bl ttf_i16
    mov x21, x0                      // raw xmin (sx)
    add w0, w19, #4
    bl ttf_i16
    mov x22, x0                      // raw ymin
    add w0, w19, #6
    bl ttf_i16
    cmp x0, x21
    b.le bb_err                      // xmax <= xmin
    mov x23, x0                      // raw xmax
    add w0, w19, #8
    bl ttf_i16
    cmp x0, x22
    b.le bb_err                      // ymax <= ymin
    mov x10, x0                      // raw ymax
    // out[0] = floor(xmin*sx)
    scvtf d0, x21
    fmul d0, d0, d2
    frintm d0, d0
    fcvtzs w0, d0
    str w0, [x20, #0]
    scvtf d0, x22
    fmul d0, d0, d3
    frintm d0, d0
    fcvtzs w0, d0
    str w0, [x20, #4]
    scvtf d0, x23
    fmul d0, d0, d2
    frintp d0, d0
    fcvtzs w0, d0
    str w0, [x20, #8]
    scvtf d0, x10
    fmul d0, d0, d3
    frintp d0, d0
    fcvtzs w0, d0
    str w0, [x20, #12]
    mov w0, wzr
    b bb_ret
bb_err:
    mov w0, #-1
bb_ret:
    ldp x23, xzr, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_mid2(w0 = ia, w1 = ib, w2 = idst) — points[idst] = midpoint(a, b).
// Leaf; clobbers d0-d5, x9-x14.
.type ttf_mid2, @function
ttf_mid2:
    cbz w2, mid2_dbg
    b mid2_go
mid2_dbg:
    stp x29, x30, [sp, #-16]!
    str w0, [sp, #-16]!
    str w1, [sp, #-16]!
    adr x0, msg_Lmid0
    bl uart_puts
    ldr x0, [sp, #8]
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    ldr x0, [sp, #0]
    bl uart_putdec
    adr x0, msg_Lnl
    bl uart_puts
    add sp, sp, #16
    ldp x29, x30, [sp], #16
    mov w2, wzr
mid2_go:
    adrp x9, ttf_points
    add x9, x9, :lo12:ttf_points
    mov x10, x0
    lsl x10, x10, #4
    add x10, x9, x10
    ldr d0, [x10, #0]
    ldr d1, [x10, #8]
    mov x11, x1
    lsl x11, x11, #4
    add x11, x9, x11
    ldr d2, [x11, #0]
    ldr d3, [x11, #8]
    fadd d0, d0, d2
    fadd d1, d1, d3
    fmov d4, #0.5
    fmul d0, d0, d4
    fmul d1, d1, d4
    mov x12, x2
    lsl x12, x12, #4
    add x12, x9, x12
    str d0, [x12, #0]
    str d1, [x12, #8]
    ret

// ttf_simple_flags(w0 = off, w1 = numPts, x2 = flags)
//   -> x0 = 0 ok / -1, x1 = new offset
.type ttf_simple_flags, @function
ttf_simple_flags:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov w19, w0                      // off
    mov w20, w1                      // numPts
    mov x21, x2                      // flags
    mov w22, wzr                     // value
    mov w23, wzr                     // repeat
    mov w24, wzr                     // i
sf_loop:
    cmp w24, w20
    b.hs sf_done
    cbz w23, sf_read
    sub w23, w23, #1
    b sf_store
sf_read:
    mov w0, w19
    mov w1, #1
    bl ttf_safe
    cbz w0, sf_err
    mov w0, w19
    bl ttf_u8
    add w19, w19, #1
    mov w22, w0
    tst w0, #8
    b.eq sf_store
    mov w0, w19
    mov w1, #1
    bl ttf_safe
    cbz w0, sf_err
    mov w0, w19
    bl ttf_u8
    add w19, w19, #1
    mov w23, w0
sf_store:
    strb w22, [x21, x24]
    add w24, w24, #1
    b sf_loop
sf_done:
    mov x0, xzr
    mov x1, x19                      // zero-extended offset
    b sf_ret
sf_err:
    mov x0, #-1
sf_ret:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_simple_points(w0 = off, w1 = numPts, x2 = flags, x3 = points ptr)
//   points are {double x, double y} pairs. Returns 0 / -1.
.type ttf_simple_points, @function
ttf_simple_points:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    mov w19, w0                      // off
    mov w20, w1                      // numPts
    mov x21, x2                      // flags
    mov x22, x3                      // points
    mov x25, xzr                     // accum
    mov w24, wzr                     // i
sp_xloop:
    cmp w24, w20
    b.hs sp_ylead
    ldrb w28, [x21, x24]             // flag (survives safe/u8 calls)
    tst w28, #2
    b.ne sp_xsmall
    tst w28, #0x10
    b.ne sp_xstore
    mov w0, w19
    mov w1, #2
    bl ttf_safe
    cbz w0, sp_err
    mov w0, w19
    bl ttf_i16
    add x25, x25, x0
    add w19, w19, #2
    b sp_xstore
sp_xsmall:
    mov w0, w19
    mov w1, #1
    bl ttf_safe
    cbz w0, sp_err
    mov w0, w19
    bl ttf_u8
    add w19, w19, #1
    and x10, x28, #0x10
    cmp x10, #0
    cset x12, ne                     // bit = !!(flag & POSITIVE)
    neg x11, x12                     // -bit
    eor x10, x0, x11                 // value ^ -bit
    add x10, x10, x12                // + bit
    sub x25, x25, x10                // accum -= (value ^ -bit) + bit
    b sp_xstore
sp_xstore:
    scvtf d0, x25
    mov x10, x24
    lsl x10, x10, #4
    str d0, [x22, x10]
    add w24, w24, #1
    b sp_xloop
sp_ylead:
    mov x25, xzr
    mov w24, wzr
sp_yloop:
    cmp w24, w20
    b.hs sp_done
    ldrb w28, [x21, x24]
    tst w28, #4
    b.ne sp_ysmall
    tst w28, #0x20
    b.ne sp_ystore
    mov w0, w19
    mov w1, #2
    bl ttf_safe
    cbz w0, sp_err
    mov w0, w19
    bl ttf_i16
    add x25, x25, x0
    add w19, w19, #2
    b sp_ystore
sp_ysmall:
    mov w0, w19
    mov w1, #1
    bl ttf_safe
    cbz w0, sp_err
    mov w0, w19
    bl ttf_u8
    add w19, w19, #1
    and x10, x28, #0x20
    cmp x10, #0
    cset x12, ne
    neg x11, x12
    eor x10, x0, x11
    add x10, x10, x12
    sub x25, x25, x10
    b sp_ystore
sp_ystore:
    scvtf d0, x25
    mov x10, x24
    lsl x10, x10, #4
    add x10, x22, x10
    str d0, [x10, #8]
    add w24, w24, #1
    b sp_yloop
sp_done:
    mov x0, xzr
    b sp_ret
sp_err:
    mov x0, #-1
sp_ret:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_decode_contour(x0 = flags ptr, w1 = basePoint, w2 = count) -> 0 / -1
.type ttf_decode_contour, @function
ttf_decode_contour:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    mov x19, x0                      // flags (mutates like C)
    mov w20, w1                      // basePoint (mutates)
    mov w21, w2                      // count (mutates)
    cmp w21, #2
    b.lo dc_ret0
    ldrb w9, [x19]
    tst w9, #1
    b.ne dc_first_on
    mov x10, x21
    sub x10, x10, #1
    ldrb w9, [x19, x10]
    tst w9, #1
    b.ne dc_last_on
    // looseEnd = new midpoint(first, last)
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w10, [x9]
    cmp w10, #TTF_MAX_POINTS
    b.hs dc_err
    mov w22, w10                     // looseEnd
    mov w0, w20
    mov w1, w20
    add w1, w1, w21
    sub w1, w1, #1
    mov w2, w22
    bl ttf_mid2
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    b dc_have_loose
dc_first_on:
    mov w22, w20
    add w20, w20, #1
    add x19, x19, #1
    sub w21, w21, #1
    b dc_have_loose
dc_last_on:
    sub w21, w21, #1
    add w22, w20, w21
dc_have_loose:
    mov w23, w22                     // beg
    mov w25, wzr                     // gotCtrl
    mov w26, wzr                     // i
dc_loop:
    cmp w26, w21
    b.hs dc_tail
    add w27, w20, w26                // cur
    ldrb w9, [x19, x26]
    tst w9, #1
    b.ne dc_oncurve
    cbz w25, dc_setctrl
    // center = midpoint(ctrl, cur); curve {beg, center, ctrl}; beg=center
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w10, [x9]
    cmp w10, #TTF_MAX_POINTS
    b.hs dc_err
    mov w28, w10                     // center
    mov w0, w24
    mov w1, w27
    mov w2, w28
    bl ttf_mid2
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    bl dc_append_curve_ac              // curve {beg=w23, end=w28, ctrl=w24}
    cbz x0, dc_err
    mov w23, w28
dc_setctrl:
    mov w24, w27
    mov w25, #1
    b dc_next
dc_oncurve:
    cbz w25, dc_line
    // curve {beg, cur, ctrl}
    mov w28, w27
    bl dc_append_curve_ac
    cbz x0, dc_err
    b dc_begcur
dc_line:
    bl dc_append_line_bc               // line {beg=w23, cur=w27}
    cbz x0, dc_err
dc_begcur:
    mov w23, w27
    mov w25, wzr
dc_next:
    add w26, w26, #1
    b dc_loop
dc_tail:
    cbz w25, dc_tail_line
    mov w28, w22
    bl dc_append_curve_ac
    cbz x0, dc_err
    b dc_ret0
dc_tail_line:
    mov w27, w22
    bl dc_append_line_bc
    cbz x0, dc_err
dc_ret0:
    mov x0, xzr
    b dc_ret
dc_err:
    mov x0, #-1
dc_ret:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// dc_append_curve_ac: curve {beg=w23, end=w28, ctrl=w24}; x0=1 ok / 0 fail.
// Clobbers x9-x12 only (preserves x19-x28, lr).
.type dc_append_curve_ac, @function
dc_append_curve_ac:
    adrp x9, ttf_num_curves
    add x9, x9, :lo12:ttf_num_curves
    ldr w10, [x9]
    cmp w10, #TTF_MAX_CURVES
    b.hs dca_fail
    adrp x11, ttf_curves
    add x11, x11, :lo12:ttf_curves
    mov x12, x10
    lsl x12, x12, #3
    add x11, x11, x12
    strh w23, [x11, #0]
    strh w28, [x11, #2]
    strh w24, [x11, #4]
    add w10, w10, #1
    str w10, [x9]
    mov x0, #1
    ret
dca_fail:
    mov x0, xzr
    ret

// dc_append_line_bc: line {beg=w23, end=w27}; x0=1 ok / 0 fail.
.type dc_append_line_bc, @function
dc_append_line_bc:
    adrp x9, ttf_num_lines
    add x9, x9, :lo12:ttf_num_lines
    ldr w10, [x9]
    cmp w10, #TTF_MAX_LINES
    b.hs dcl_fail
    adrp x11, ttf_lines
    add x11, x11, :lo12:ttf_lines
    mov x12, x10
    lsl x12, x12, #2
    add x11, x11, x12
    strh w23, [x11, #0]
    strh w27, [x11, #2]
    add w10, w10, #1
    str w10, [x9]
    mov x0, #1
    ret
dcl_fail:
    mov x0, xzr
    ret

// ttf_simple_outline(w0 = offset (at endPts), w1 = numContours) -> 0 / -1
.type ttf_simple_outline, @function
ttf_simple_outline:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #512                 // endPts[256] on stack
    mov x28, sp                      // endPts base
    mov w19, w0                      // offset
    mov w20, w1                      // numContours
    adr x0, msg_Lso
    bl uart_puts
    mov x0, x19
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    cmp w20, #256
    b.hi so_err
    cbz w20, so_err
    mov w0, w19
    mov w1, w20, lsl #1
    add w1, w1, #2
    bl ttf_safe
    cbz w0, so_err
    adr x0, msg_Lsafe
    bl uart_puts
    mov w0, w19
    mov x10, x20
    sub x10, x10, #1
    add w0, w0, w10, lsl #1
    bl ttf_u16                       // last endPt
    mov w9, #0xFFFF
    cmp w0, w9
    b.eq so_err
    add w21, w0, #1                  // numPts
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w22, [x9]                    // basePoint
    add w9, w22, w21
    cmp w9, #TTF_MAX_POINTS
    b.hi so_err
    adr x0, msg_Lnp
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov w24, wzr                     // i
so_load_end:
    cmp w24, w20
    b.hs so_check_end
    mov w0, w19
    add w0, w0, w24, lsl #1
    bl ttf_u16
    strh w0, [x28, x24, lsl #1]
    add w24, w24, #1
    b so_load_end
so_check_end:
    mov w24, wzr
so_check_loop:
    add w9, w24, #1
    cmp w9, w20
    b.hs so_decoded
    ldrh w10, [x28, x24, lsl #1]
    ldrh w11, [x28, x9, lsl #1]
    add w10, w10, #1
    cmp w11, w10
    b.lo so_err                      // endPts[i+1] < endPts[i]+1
    add w24, w24, #1
    b so_check_loop
so_decoded:
    adr x0, msg_Lend0
    bl uart_puts
    ldrh w0, [x28, #0]
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov w0, w19
    add w0, w0, w20, lsl #1
    mov w19, w0
    bl ttf_u16                       // instructionLength
    add w19, w19, #2
    add w19, w19, w0
    mov w0, w19
    mov w1, w21
    adrp x2, ttf_flags
    add x2, x2, :lo12:ttf_flags
    bl ttf_simple_flags
    cmn x0, #1
    b.eq so_err
    mov w19, w1                      // new offset
    adr x0, msg_Lfl
    bl uart_puts
    adrp x3, ttf_points
    add x3, x3, :lo12:ttf_points
    mov x10, x22
    lsl x10, x10, #4
    add x3, x3, x10
    mov w0, w19
    mov w1, w21
    adrp x2, ttf_flags
    add x2, x2, :lo12:ttf_flags
    bl ttf_simple_points
    cmn x0, #1
    b.eq so_err
    adr x0, msg_Lpt3
    bl uart_puts
    adrp x11, ttf_points
    add x11, x11, :lo12:ttf_points
    mov x10, x22
    lsl x10, x10, #4
    add x11, x11, x10
    ldr x0, [x11, #0]
    bl uart_puthex_min
    adr x0, msg_Lsp
    bl uart_puts
    adrp x11, ttf_points
    add x11, x11, :lo12:ttf_points
    mov x10, x22
    lsl x10, x10, #4
    add x11, x11, x10
    ldr x0, [x11, #8]
    bl uart_puthex_min
    adr x0, msg_Lnl
    bl uart_puts
    adr x0, msg_Lpts
    bl uart_puts
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    add w10, w22, w21
    str w10, [x9]
    mov w23, wzr                     // beg
    mov w24, wzr                     // i
so_contours:
    cmp w24, w20
    b.hs so_done
    ldrh w10, [x28, x24, lsl #1]
    sub w2, w10, w23
    add w2, w2, #1                   // count
    mov w27, w2
    adr x0, msg_Lcnt
    bl uart_puts
    mov x0, x27
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov w2, w27
    adrp x0, ttf_flags
    add x0, x0, :lo12:ttf_flags
    add x0, x0, x23
    add w1, w22, w23                 // basePoint+beg
    bl ttf_decode_contour
    cmn x0, #1
    b.eq so_err
    adr x0, msg_Ldc
    bl uart_puts
    adrp x11, ttf_points
    add x11, x11, :lo12:ttf_points
    mov x10, x22
    lsl x10, x10, #4
    add x11, x11, x10
    ldr x0, [x11, #0]
    bl uart_puthex_min
    adr x0, msg_Lsp
    bl uart_puts
    adrp x11, ttf_points
    add x11, x11, :lo12:ttf_points
    mov x10, x22
    lsl x10, x10, #4
    add x11, x11, x10
    ldr x0, [x11, #8]
    bl uart_puthex_min
    adr x0, msg_Lnl
    bl uart_puts
    ldrh w23, [x28, x24, lsl #1]
    add w23, w23, #1                 // beg = endPts[i]+1
    add w24, w24, #1
    b so_contours
so_done:
    mov x0, xzr
    b so_ret
so_err:
    mov x0, #-1
so_ret:
    add sp, sp, #512
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_transform_points(w0 = startIdx, w1 = count, x2 = trf[6] doubles)
.type ttf_transform_points, @function
ttf_transform_points:
    adrp x9, ttf_points
    add x9, x9, :lo12:ttf_points
    mov x10, x0
    lsl x10, x10, #4
    add x9, x9, x10                  // pt ptr
    mov w11, wzr                     // i
tp_loop:
    cmp w11, w1
    b.hs tp_done
    ldr d0, [x9, #0]
    ldr d1, [x9, #8]
    ldr d2, [x2, #0]
    fmul d2, d0, d2
    ldr d3, [x2, #16]
    fmul d3, d1, d3
    fadd d2, d2, d3
    ldr d3, [x2, #32]
    fadd d2, d2, d3                  // nx
    ldr d3, [x2, #8]
    fmul d3, d0, d3
    ldr d4, [x2, #24]
    fmul d4, d1, d4
    fadd d3, d3, d4
    ldr d4, [x2, #40]
    fadd d3, d3, d4                  // ny
    str d2, [x9, #0]
    str d3, [x9, #8]
    add x9, x9, #16
    add w11, w11, #1
    b tp_loop
tp_done:
    ret

// ttf_compound_outline(w0 = offset, w1 = recDepth) -> 0 / -1
.type ttf_compound_outline, @function
ttf_compound_outline:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #64                  // local[6] doubles at sp
    mov w19, w0                      // offset
    mov w20, w1                      // recDepth
    cmp w20, #4
    b.hs co_err                      // recDepth >= 4
co_loop:
    str xzr, [sp, #0]
    str xzr, [sp, #8]
    str xzr, [sp, #16]
    str xzr, [sp, #24]
    str xzr, [sp, #32]
    str xzr, [sp, #40]
    mov w0, w19
    mov w1, #4
    bl ttf_safe
    cbz w0, co_err
    mov w0, w19
    bl ttf_u16
    mov w21, w0                      // flags
    add w0, w19, #2
    bl ttf_u16
    mov w22, w0                      // glyph
    add w19, w19, #4
    tst w21, #2
    b.eq co_err                      // ACTUAL_XY_OFFSETS required
    tst w21, #1
    b.ne co_off_large
    mov w0, w19
    mov w1, #2
    bl ttf_safe
    cbz w0, co_err
    adrp x9, g_ttf_mem
    add x9, x9, :lo12:g_ttf_mem
    ldr x9, [x9]
    add x9, x9, x19
    ldrsb x10, [x9, #0]
    scvtf d0, x10
    str d0, [sp, #32]
    ldrsb x10, [x9, #1]
    scvtf d0, x10
    str d0, [sp, #40]
    add w19, w19, #2
    b co_scales
co_off_large:
    mov w0, w19
    mov w1, #4
    bl ttf_safe
    cbz w0, co_err
    mov w0, w19
    bl ttf_i16
    scvtf d0, x0
    str d0, [sp, #32]
    add w0, w19, #2
    bl ttf_i16
    scvtf d0, x0
    str d0, [sp, #40]
    add w19, w19, #4
    b co_scales
co_scales:
    tst w21, #0x008
    b.ne co_single
    tst w21, #0x040
    b.ne co_xy
    tst w21, #0x080
    b.ne co_matrix
    fmov d0, #1.0
    str d0, [sp, #0]
    str d0, [sp, #24]
    b co_recurse
co_single:
    mov w0, w19
    mov w1, #2
    bl ttf_safe
    cbz w0, co_err
    mov w0, w19
    bl ttf_i16
    scvtf d0, x0
    adrp x9, tf_16384
    ldr d1, [x9, :lo12:tf_16384]
    fdiv d0, d0, d1
    str d0, [sp, #0]
    str d0, [sp, #24]
    add w19, w19, #2
    b co_recurse
co_xy:
    mov w0, w19
    mov w1, #4
    bl ttf_safe
    cbz w0, co_err
    mov w0, w19
    bl ttf_i16
    scvtf d0, x0
    adrp x9, tf_16384
    ldr d1, [x9, :lo12:tf_16384]
    fdiv d0, d0, d1
    str d0, [sp, #0]
    add w0, w19, #2
    bl ttf_i16
    scvtf d0, x0
    adrp x9, tf_16384
    ldr d1, [x9, :lo12:tf_16384]
    fdiv d0, d0, d1
    str d0, [sp, #24]
    add w19, w19, #4
    b co_recurse
co_matrix:
    mov w0, w19
    mov w1, #8
    bl ttf_safe
    cbz w0, co_err
    mov w25, #0                      // k 0..3 -> slots 0,8,16,24
co_matrix_loop:
    cmp w25, #4
    b.hs co_matrix_done
    mov w0, w19
    add w0, w0, w25, lsl #1
    bl ttf_i16
    scvtf d0, x0
    adrp x9, tf_16384
    ldr d1, [x9, :lo12:tf_16384]
    fdiv d0, d0, d1
    mov x10, x25
    lsl x10, x10, #3
    str d0, [sp, x10]
    add w25, w25, #1
    b co_matrix_loop
co_matrix_done:
    add w19, w19, #8
co_recurse:
    mov w0, w22
    bl ttf_outline_offset
    cmn x0, #1
    b.eq co_err
    cbz x0, co_next
    mov x27, x0                      // outline off (saved)
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w23, [x9]                    // basePoint
    mov w0, w27
    add w1, w20, #1
    bl ttf_decode_outline
    cmn x0, #1
    b.eq co_err
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w9, [x9]
    sub w9, w9, w23
    mov w0, w23
    mov w1, w9
    mov x2, sp
    bl ttf_transform_points
co_next:
    tst w21, #0x020
    b.ne co_loop
    mov x0, xzr
    b co_ret
co_err:
    mov x0, #-1
co_ret:
    add sp, sp, #64
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_decode_outline(w0 = offset, w1 = recDepth) -> 0 / -1
.type ttf_decode_outline, @function
ttf_decode_outline:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0
    mov w20, w1
    mov w0, w19
    mov w1, #10
    bl ttf_safe
    cbz w0, do_err
    mov w0, w19
    bl ttf_i16
    mov w21, w0
    adr x0, msg_Lnc
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    cmp w21, #0
    b.gt do_simple
    b.lt do_compound
    mov x0, xzr
    b do_ret
do_simple:
    mov w1, w21                      // numContours
    add w0, w19, #10
    bl ttf_simple_outline
    b do_ret
do_compound:
    add w0, w19, #10
    mov w1, w20
    bl ttf_compound_outline
    b do_ret
do_err:
    mov x0, #-1
do_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_clip(w0 = numPoints, w1 = width, w2 = height)
.type ttf_clip, @function
ttf_clip:
    adrp x9, ttf_points
    add x9, x9, :lo12:ttf_points
    scvtf d2, x1                     // (double)width
    scvtf d3, x2                     // (double)height
    mov w10, wzr                     // i
clip_loop:
    cmp w10, w0
    b.hs clip_done
    mov x11, x10
    lsl x11, x11, #4
    add x13, x9, x11                 // point ptr
    ldr d0, [x13, #0]
    fcmp d0, #0.0
    b.ge 1f
    fmov d0, xzr
1:
    fcmp d0, d2
    b.lt 2f
    fmov x12, d2                     // nextafter(width, 0): bits-1
    sub x12, x12, #1
    fmov d0, x12
2:
    str d0, [x13, #0]
    ldr d1, [x13, #8]
    fcmp d1, #0.0
    b.ge 3f
    fmov d1, xzr
3:
    fcmp d1, d3
    b.lt 4f
    fmov x12, d3
    sub x12, x12, #1
    fmov d1, x12
4:
    str d1, [x13, #8]
    add w10, w10, #1
    b clip_loop
clip_done:
    ret

// ttf_is_flat(w0 = beg, w1 = ctrl, w2 = end) -> w0 = 1 flat / 0 not
.type ttf_is_flat, @function
ttf_is_flat:
    adrp x9, ttf_points
    add x9, x9, :lo12:ttf_points
    mov x10, x0
    lsl x10, x10, #4
    add x10, x9, x10
    ldr d0, [x10, #0]                // a.x
    ldr d1, [x10, #8]                // a.y
    mov x11, x1
    lsl x11, x11, #4
    add x11, x9, x11
    ldr d2, [x11, #0]                // b.x
    ldr d3, [x11, #8]                // b.y
    mov x12, x2
    lsl x12, x12, #4
    add x12, x9, x12
    ldr d4, [x12, #0]                // c.x
    ldr d5, [x12, #8]                // c.y
    fsub d2, d2, d0                  // g.x
    fsub d3, d3, d1                  // g.y
    fsub d4, d4, d0                  // h.x
    fsub d5, d5, d1                  // h.y
    fmul d2, d2, d5                  // g.x*h.y
    fmul d3, d4, d3                  // h.x*g.y (order preserved)
    fsub d2, d2, d3
    fabs d2, d2
    fmov d3, #2.0
    fcmp d2, d3
    cset w0, le
    ret

// ttf_tesselate_curve(w0 = beg, w1 = end, w2 = ctrl) -> 0 / -1
// Stack of 10 pending curves (8 bytes each: beg,end,ctrl,pad).
.type ttf_tess_curve, @function
ttf_tess_curve:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #80                  // stack[10]
    mov x22, sp
    mov w19, w0                      // beg
    mov w20, w1                      // end
    mov w21, w2                      // ctrl
    mov w23, wzr                     // top
tc_loop:
    mov w0, w19
    mov w1, w21
    mov w2, w20
    bl ttf_is_flat
    cmp w0, #0
    b.ne tc_emit
    cmp w23, #10
    b.lo tc_split
tc_emit:
    adrp x9, ttf_num_lines
    add x9, x9, :lo12:ttf_num_lines
    ldr w10, [x9]
    cmp w10, #TTF_MAX_LINES
    b.hs tc_err
    adrp x11, ttf_lines
    add x11, x11, :lo12:ttf_lines
    mov x12, x10
    lsl x12, x12, #2
    add x11, x11, x12
    strh w19, [x11, #0]
    strh w20, [x11, #2]
    add w10, w10, #1
    str w10, [x9]
    cbz w23, tc_done
    sub w23, w23, #1
    mov x10, x23
    lsl x10, x10, #3
    add x10, x22, x10
    ldrh w19, [x10, #0]
    ldrh w20, [x10, #2]
    ldrh w21, [x10, #4]
    b tc_loop
tc_split:
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w24, [x9]                    // ctrl0 = numPoints
    cmp w24, #TTF_MAX_POINTS
    b.hs tc_err
    mov w0, w19
    mov w1, w21
    mov w2, w24
    bl ttf_mid2
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    mov w25, w10                     // ctrl1 = numPoints (after inc)
    cmp w25, #TTF_MAX_POINTS
    b.hs tc_err
    mov w0, w21
    mov w1, w20
    mov w2, w25
    bl ttf_mid2
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    mov w26, w10                     // pivot = numPoints (after inc)
    cmp w26, #TTF_MAX_POINTS
    b.hs tc_err
    mov w0, w24
    mov w1, w25
    mov w2, w26
    bl ttf_mid2
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    // stack[top++] = {beg, pivot, ctrl0}
    mov x10, x23
    lsl x10, x10, #3
    add x10, x22, x10
    strh w19, [x10, #0]
    strh w26, [x10, #2]
    strh w24, [x10, #4]
    add w23, w23, #1
    mov w19, w26                     // beg = pivot
    mov w21, w25                     // ctrl = ctrl1 (end unchanged)
    b tc_loop
tc_done:
    mov x0, xzr
    b tc_ret
tc_err:
    mov x0, #-1
tc_ret:
    add sp, sp, #80
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_tesselate_curves() -> 0 / -1
.type ttf_tess_curves, @function
ttf_tess_curves:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov w19, wzr
tsc_loop:
    adrp x9, ttf_num_curves
    add x9, x9, :lo12:ttf_num_curves
    ldr w9, [x9]
    cmp w19, w9
    b.hs tsc_done
    adrp x10, ttf_curves
    add x10, x10, :lo12:ttf_curves
    mov x11, x19
    lsl x11, x11, #3
    add x10, x10, x11
    ldrh w0, [x10, #0]               // beg
    ldrh w1, [x10, #2]               // end
    ldrh w2, [x10, #4]               // ctrl
    bl ttf_tess_curve
    cmn x0, #1
    b.eq tsc_err
    add w19, w19, #1
    b tsc_loop
tsc_done:
    mov x0, xzr
    b tsc_ret
tsc_err:
    mov x0, #-1
tsc_ret:
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_draw_line(w0 = beg, w1 = end, w2 = width) — coverage accumulation.
// Leaf except no calls; doubles in d8-d14, ints in w21-w26.
.type ttf_draw_line, @function
ttf_draw_line:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    adrp x19, ttf_cells
    add x19, x19, :lo12:ttf_cells
    mov x20, x2                      // width (zero-extended w2)
    mov w27, w3                      // height
    adrp x9, ttf_points
    add x9, x9, :lo12:ttf_points
    mov x10, x0
    lsl x10, x10, #4
    add x10, x9, x10
    ldr d8, [x10, #0]                // origin.x
    ldr d9, [x10, #8]                // origin.y
    mov x11, x1
    lsl x11, x11, #4
    add x11, x9, x11
    ldr d10, [x11, #0]               // goal.x
    ldr d11, [x11, #8]               // goal.y
    fsub d12, d10, d8                // delta.x -> d12 (reused later? keep in d12/d13)
    fsub d13, d11, d9                // delta.y
    // dir.x = SIGN(delta.x) in w23, dir.y in w24 (delta kept in d12/d13)
    fcmp d12, #0.0
    cset w23, gt
    fcmp d12, #0.0
    cset w9, lt
    sub w23, w23, w9                 // dir.x = SIGN(delta.x)
    fcmp d13, #0.0
    cset w24, gt
    fcmp d13, #0.0
    cset w9, lt
    sub w24, w24, w9                 // dir.y = SIGN(delta.y)
    cbz w24, dl_ret                  // horizontal: nothing to draw
    // crossingIncr.x -> d6, .y -> d7
    cbz w23, dl_incx1
    fmov d6, #1.0
    fdiv d6, d6, d12
    fabs d6, d6
    b dl_incy
dl_incx1:
    fmov d6, #1.0
dl_incy:
    fmov d7, #1.0
    fdiv d7, d7, d13
    fabs d7, d7
    mov w25, wzr                     // numSteps
    mov w26, wzr                     // step
    cbz w23, dl_pxx
    cmp w23, #0
    b.lt dl_pxneg
    // dir.x > 0
    fmov d0, d8
    frintm d0, d0
    fcvtzs w21, d0                   // pixel.x = floor(ox)
    scvtf d0, w21
    fsub d0, d8, d0
    fmul d4, d0, d6
    fsub d4, d6, d4                  // nextCrossing.x
    fmov d0, d10
    frintp d0, d0
    fcvtzs w9, d0                    // ceil(goal.x)
    fmov d0, d8
    frintm d0, d0
    fcvtzs w10, d0                   // floor(ox)
    sub w9, w9, w10
    sub w9, w9, #1
    add w25, w25, w9
    b dl_pxy
dl_pxneg:
    fmov d0, d8
    frintp d0, d0
    fcvtzs w9, d0
    sub w21, w9, #1                  // pixel.x = ceil(ox)-1
    scvtf d0, w21
    fsub d0, d8, d0
    fmul d4, d0, d6                  // nextCrossing.x
    frintp d0, d8
    fcvtzs w10, d0                   // ceil(ox)
    fmov d0, d10
    frintm d0, d0
    fcvtzs w9, d0                    // floor(goal.x)
    sub w9, w10, w9
    sub w9, w9, #1
    add w25, w25, w9
    b dl_pxy
dl_pxx:
    fmov d0, d8
    frintm d0, d0
    fcvtzs w21, d0                   // pixel.x = floor(ox)
    adrp x9, tf_100
    ldr d4, [x9, :lo12:tf_100]       // nextCrossing.x = 100
dl_pxy:
    cmp w24, #0
    b.lt dl_pyneg
    fmov d0, d9
    frintm d0, d0
    fcvtzs w22, d0                   // pixel.y = floor(oy)
    scvtf d0, w22
    fsub d0, d9, d0
    fmul d5, d0, d7
    fsub d5, d7, d5                  // nextCrossing.y
    fmov d0, d11
    frintp d0, d0
    fcvtzs w9, d0                    // ceil(goal.y)
    fmov d0, d9
    frintm d0, d0
    fcvtzs w10, d0                   // floor(oy)
    sub w9, w9, w10
    sub w9, w9, #1
    add w25, w25, w9
    b dl_go
dl_pyneg:
    fmov d0, d9
    frintp d0, d0
    fcvtzs w9, d0
    sub w22, w9, #1                  // pixel.y = ceil(oy)-1
    scvtf d0, w22
    fsub d0, d9, d0
    fmul d5, d0, d7                  // nextCrossing.y (C uses incr.y here too)
    frintp d0, d9
    fcvtzs w10, d0                   // ceil(oy)
    fmov d0, d11
    frintm d0, d0
    fcvtzs w9, d0                    // floor(goal.y)
    sub w9, w10, w9
    sub w9, w9, #1
    add w25, w25, w9
    cmp w25, #1000
    b.ls dl_go
    adr x0, msg_Ldl
    bl uart_puts
    fmov d0, d8
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    fmov d0, d9
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    fmov d0, d10
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    fmov d0, d11
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov x0, x25
    bl uart_putdec
    adr x0, msg_Lnl
    bl uart_puts
dl_go:
    fcmp d4, d5
    fcsel d13, d4, d5, le            // nextDistance = min(ncx, ncy); d13 free now
    // delta.y needed again in loop: recompute into d15 from goal/origin
    fsub d15, d11, d9                // delta.y (reload each iter? keep d15)
    fmov d14, #0.5
    fmul d14, d12, d14               // halfDeltaX (d12 still delta.x)
    fmov d12, xzr                    // prevDistance = 0
dl_loop:
    cmp w26, w25
    b.hs dl_tail
    cmp w21, w20
    b.hs dl_oob
    cmp w22, w27
    b.hs dl_oob
    fadd d0, d12, d13                // prev+next
    fmul d0, d0, d14
    fadd d0, d8, d0                  // xAverage
    fsub d1, d13, d12
    fmul d1, d1, d15                 // yDifference
    mov x10, x22
    mul x10, x10, x20
    add x10, x10, x21
    lsl x10, x10, #4
    add x10, x19, x10                // cell ptr
    ldr d2, [x10, #8]
    fadd d2, d2, d1
    str d2, [x10, #8]                // cover += yDiff
    scvtf d3, w21
    fsub d0, d0, d3                  // xAverage -= pixel.x
    fmov d3, #1.0
    fsub d3, d3, d0
    fmul d3, d3, d1
    ldr d2, [x10, #0]
    fadd d2, d2, d3
    str d2, [x10, #0]                // area += (1-xAvg)*yDiff
    fmov d12, d13                    // prev = next
    fcmp d4, d5
    cset w9, lt                      // alongX
    cbz w9, dl_stepy
    add w21, w21, w23
    fadd d4, d4, d6
    b dl_nextdist
dl_stepy:
    add w22, w22, w24
    fadd d5, d5, d7
dl_nextdist:
    fcmp d4, d5
    fcsel d13, d4, d5, le
    add w26, w26, #1
    b dl_loop
dl_tail:
    fmov d1, #1.0
    fadd d0, d12, d1
    fmul d0, d0, d14
    fadd d0, d8, d0                  // xAverage (tail)
    fsub d1, d1, d12
    fmul d1, d1, d15                 // yDifference (tail)
    mov x10, x22
    mul x10, x10, x20
    add x10, x10, x21
    lsl x10, x10, #4
    add x10, x19, x10
    ldr d2, [x10, #8]
    fadd d2, d2, d1
    str d2, [x10, #8]
    scvtf d3, w21
    fsub d0, d0, d3
    fmov d3, #1.0
    fsub d3, d3, d0
    fmul d3, d3, d1
    ldr d2, [x10, #0]
    fadd d2, d2, d3
    str d2, [x10, #0]
    b dl_ret
dl_oob:
    adr x0, msg_Loob
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov x0, x22
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    fmov d0, d8
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    fmov d0, d9
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    fmov d0, d10
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    fmov d0, d11
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov x0, x25
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov x0, x26
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov x0, x27
    bl uart_putdec
    adr x0, msg_Lnl
    bl uart_puts
    b dl_ret
dl_ret:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_draw_lines(w0 = width)
.type ttf_draw_lines, @function
ttf_draw_lines:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov w20, w0
    mov w21, w1
    mov w19, wzr
dls_loop:
    adrp x9, ttf_num_lines
    add x9, x9, :lo12:ttf_num_lines
    ldr w9, [x9]
    cmp w19, w9
    b.hs dl_done
    adrp x10, ttf_lines
    add x10, x10, :lo12:ttf_lines
    mov x11, x19
    lsl x11, x11, #2
    add x10, x10, x11
    ldrh w0, [x10, #0]
    ldrh w1, [x10, #2]
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w9, [x9]
    cmp w0, w9
    b.hs dls_bad
    cmp w1, w9
    b.hs dls_bad
    mov w2, w20
    mov w3, w21
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    bl ttf_draw_line
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    add w19, w19, #1
    b dls_loop
dls_bad:
    str w0, [sp, #-16]!
    str w1, [sp, #-16]!
    str w9, [sp, #-16]!
    adr x0, msg_Lbadline
    bl uart_puts
    ldr x0, [sp, #16]
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    ldr x0, [sp, #8]
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    ldr x0, [sp, #0]
    bl uart_putdec
    adr x0, msg_Lnl
    bl uart_puts
    add sp, sp, #24
    add w19, w19, #1
    b dls_loop
dl_done:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_post_process(x0 = image, w1 = width, w2 = height)
.type ttf_post_process, @function
ttf_post_process:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mul x20, x20, x2                 // numPixels (x1/x2 zero-extended)
    mov x21, xzr                     // i
    fmov d8, xzr                     // accum = 0
    adrp x9, ttf_cells
    add x9, x9, :lo12:ttf_cells
pp_loop:
    cmp x21, x20
    b.hs pp_done
    mov x10, x21
    lsl x10, x10, #4
    add x10, x9, x10
    ldr d0, [x10, #0]                // area
    fadd d0, d8, d0
    fabs d0, d0
    fmov d1, #1.0
    fcmp d0, d1
    fcsel d0, d0, d1, lt             // min(value, 1.0)
    adrp x11, tf_255
    ldr d1, [x11, :lo12:tf_255]
    fmul d0, d0, d1
    fmov d1, #0.5
    fadd d0, d0, d1
    fcvtzu w11, d0
    strb w11, [x19, x21]
    ldr d0, [x10, #8]                // cover (x10 still cell ptr)
    fadd d8, d8, d0
    add x21, x21, #1
    b pp_loop
pp_done:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_render_outline(x0 = trf[6], x1 = img, w2 = w, w3 = h) -> 0 / -1
.type ttf_render_outline, @function
ttf_render_outline:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov w21, w2
    mov w22, w3
    cmp w21, #1
    b.lo ro_err
    cmp w22, #1
    b.lo ro_err
    cmp w21, #TTF_MAX_IMG
    b.hi ro_err
    cmp w22, #TTF_MAX_IMG
    b.hi ro_err
    // memset cells 0 (numPixels*2 qwords)
    mov x10, x21
    mul x10, x10, x22
    lsl x10, x10, #4
    adrp x9, ttf_cells
    add x9, x9, :lo12:ttf_cells
    mov x11, x10
ro_clear:
    cbz x11, ro_cleared
    str xzr, [x9], #8
    sub x11, x11, #8
    b ro_clear
ro_cleared:
    mov w0, wzr                      // start = 0
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w1, [x9]                     // count = numPoints
    mov x2, x19                      // trf
    bl ttf_transform_points
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w0, [x9]
    mov w1, w21
    mov w2, w22
    bl ttf_clip
    adrp x9, ttf_points
    add x9, x9, :lo12:ttf_points
    adrp x10, ttf_num_points
    add x10, x10, :lo12:ttf_num_points
    ldr w10, [x10]
    mov w11, wzr
    mov w12, #0x80000000
    mov w13, #0x80000000
clips_scan:
    cmp w11, w10
    b.hs clips_done
    mov x14, x11
    lsl x14, x14, #4
    add x14, x9, x14
    ldr d0, [x14, #0]
    adrp x15, tf_1000
    ldr d1, [x15, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs w15, d0
    cmp w15, w12
    b.le 1f
    mov w12, w15
1:
    ldr d0, [x14, #8]
    adrp x15, tf_1000
    ldr d1, [x15, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs w15, d0
    cmp w15, w13
    b.le 2f
    movz w14, #0x86a0
    movk w14, #0x1, lsl #16
    cmp w15, w14
    b.le 3f
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    str w11, [sp, #-16]!
    str w15, [sp, #-16]!
    str x9, [sp, #-16]!
    adr x0, msg_Lbig
    bl uart_puts
    ldr x0, [sp, #24]
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    ldr x0, [sp, #16]
    bl uart_putdec
    adr x0, msg_Lnl
    bl uart_puts
    ldr x9, [sp, #0]
    ldr w15, [sp, #8]
    ldr w11, [sp, #16]
    add sp, sp, #24
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
3:
    mov w13, w15
2:
    add w11, w11, #1
    b clips_scan
clips_done:
    adrp x9, ttf_points
    add x9, x9, :lo12:ttf_points
    ldr d0, [x9, #0]
    ldr d1, [x9, #8]
    stp d0, d1, [sp, #-16]!
    adr x0, msg_Lpt2
    bl uart_puts
    ldr d0, [sp, #0]
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    ldr d0, [sp, #8]
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lnl
    bl uart_puts
    add sp, sp, #16
    adr x0, msg_Lclipmax
    bl uart_puts
    mov x0, x12
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    mov x0, x13
    bl uart_putdec
    adr x0, msg_Lnl
    bl uart_puts
    bl ttf_tess_curves
    cmn x0, #1
    b.eq ro_err
    mov w0, w21
    mov w1, w22
    bl ttf_draw_lines
    mov x0, x20
    mov w1, w21
    mov w2, w22
    bl ttf_post_process
    mov x0, xzr
    b ro_ret
ro_err:
    mov x0, #-1
ro_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_ttf_lazy() -> 0 ok / -1 (internal): load embedded font once.
.type fb_ttf_lazy, @function
fb_ttf_lazy:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x9, g_ttf_loaded
    add x9, x9, :lo12:g_ttf_loaded
    ldr x9, [x9]
    cbnz x9, lazy_ok
    adrp x0, fb_ttf_font_start
    add x0, x0, :lo12:fb_ttf_font_start
    adrp x1, fb_ttf_font_end
    add x1, x1, :lo12:fb_ttf_font_end
    sub x1, x1, x0
    bl fb_ttf_load
    cmn x0, #1
    b.ne lazy_ok
    mov x0, #-1
    b lazy_ret
lazy_ok:
    mov x0, xzr
lazy_ret:
    ldp x29, x30, [sp], #16
    ret

// fb_ttf_render(w0 = codepoint, w1 = pixel_size, x2 = img, x3 = cap)
//   -> x0 = 0 ok / -1 error. Metrics globals set (see header).
.global fb_ttf_render
.type fb_ttf_render, @function
fb_ttf_render:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #128                 // sx@0 sy@8 bbox@16 trf@32
    mov x28, sp
    mov w19, w0                      // codepoint
    mov w20, w1                      // pixel_size
    mov x21, x2                      // img
    mov x22, x3                      // cap
    bl fb_ttf_lazy
    cmn x0, #1
    b.eq fr_err
    cbz w20, fr_err
    cmp w20, #TTF_MAX_EM
    b.hi fr_err
    mov w0, w19
    bl fb_ttf_lookup
    cmn x0, #1
    b.eq fr_err
    mov w23, w0                      // glyph
    mov w0, w23
    bl ttf_hor_metrics
    cmn x0, #1
    b.eq fr_err
    mov x24, x0                      // advance (u32)
    mov x25, x1                      // lsb (sx)
    // sx = pxsize / upem (double), sy = sx
    scvtf d0, x20
    adrp x9, g_ttf_upem
    add x9, x9, :lo12:g_ttf_upem
    ldr w9, [x9]
    scvtf d1, x9
    fdiv d0, d0, d1
    str d0, [x28, #0]
    str d0, [x28, #8]
    // g_ttf_advance = adv * sx
    scvtf d0, x24
    ldr d1, [x28, #0]
    fmul d0, d0, d1
    adrp x9, g_ttf_advance
    add x9, x9, :lo12:g_ttf_advance
    str d0, [x9]
    // g_ttf_bearing = floor(lsb * sx)
    scvtf d0, x25
    ldr d1, [x28, #0]
    fmul d0, d0, d1
    frintm d0, d0
    fcvtzs w9, d0
    adrp x10, g_ttf_bearing
    add x10, x10, :lo12:g_ttf_bearing
    str w9, [x10]
    mov w0, w23
    bl ttf_outline_offset
    cmn x0, #1
    b.eq fr_err
    cbz x0, fr_empty
    mov x27, x0                      // outline offset
    adr x0, msg_Loff
    bl uart_puts
    mov x0, x27
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    ldr d0, [x28, #0]
    ldr d1, [x28, #8]
    mov w0, w27
    add x1, x28, #16
    bl ttf_bbox
    cmn w0, #1
    b.eq fr_err
    ldr w9, [x28, #16]               // xmin
    ldr w10, [x28, #24]              // xmax
    sub w9, w10, w9
    add w9, w9, #1
    mov w26, w9                      // w
    ldr w9, [x28, #20]               // ymin
    ldr w10, [x28, #28]              // ymax
    sub w9, w10, w9
    add w9, w9, #1
    mov w24, w9                      // h (advance no longer needed)
    cmp w26, #1
    b.lt fr_err
    cmp w24, #1
    b.lt fr_err
    cmp w26, #TTF_MAX_IMG
    b.hi fr_err
    cmp w24, #TTF_MAX_IMG
    b.hi fr_err
    mov x10, x26
    mul x10, x10, x24
    cmp x10, x22
    b.hi fr_err                      // exceeds caller capacity
    adrp x9, g_ttf_w
    add x9, x9, :lo12:g_ttf_w
    str w26, [x9]
    adrp x9, g_ttf_h
    add x9, x9, :lo12:g_ttf_h
    str w24, [x9]
    adrp x9, g_ttf_top
    add x9, x9, :lo12:g_ttf_top
    ldr w10, [x28, #28]              // ymax scaled (top above baseline)
    str w10, [x9]
    mov w9, wzr
    adrp x10, ttf_num_lines
    add x10, x10, :lo12:ttf_num_lines
    str w9, [x10]
    adrp x10, ttf_num_curves
    add x10, x10, :lo12:ttf_num_curves
    str w9, [x10]
    adrp x10, ttf_num_points
    add x10, x10, :lo12:ttf_num_points
    str w9, [x10]
    adr x0, msg_Lpre
    bl uart_puts
    adrp x9, ttf_points
    add x9, x9, :lo12:ttf_points
    ldr x0, [x9, #0]
    bl uart_puthex_min
    adr x0, msg_Lsp
    bl uart_puts
    ldr x0, [x9, #8]
    bl uart_puthex_min
    adr x0, msg_Lnl
    bl uart_puts
    mov w0, w27                      // outline offset
    mov w1, wzr                      // recDepth
    bl ttf_decode_outline
    cmn x0, #1
    b.eq fr_err
    adr x0, msg_Ldec
    bl uart_puts
    adrp x9, ttf_num_points
    add x9, x9, :lo12:ttf_num_points
    ldr w0, [x9]
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    adrp x9, ttf_num_curves
    add x9, x9, :lo12:ttf_num_curves
    ldr w0, [x9]
    bl uart_putdec
    adr x0, msg_Lnl
    bl uart_puts
    adrp x9, ttf_points
    add x9, x9, :lo12:ttf_points
    adr x0, msg_Lpt0
    bl uart_puts
    ldr x0, [x9, #0]
    bl uart_puthex_min
    adr x0, msg_Lsp
    bl uart_puts
    adrp x9, ttf_points
    add x9, x9, :lo12:ttf_points
    ldr x0, [x9, #8]
    bl uart_puthex_min
    adr x0, msg_Lnl
    bl uart_puts
    mov w12, wzr
ldp_loop:
    cmp w12, #16
    b.hs ldp_done
    adrp x11, ttf_points
    add x11, x11, :lo12:ttf_points
    mov x13, x12
    lsl x13, x13, #4
    add x13, x11, x13
    adr x0, msg_Lpt
    bl uart_puts
    adrp x11, ttf_points
    add x11, x11, :lo12:ttf_points
    mov x13, x12
    lsl x13, x13, #4
    add x13, x11, x13
    ldr d0, [x13, #0]
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lsp
    bl uart_puts
    adrp x11, ttf_points
    add x11, x11, :lo12:ttf_points
    mov x13, x12
    lsl x13, x13, #4
    add x13, x11, x13
    ldr d0, [x13, #8]
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_Lnl
    bl uart_puts
    add w12, w12, #1
    b ldp_loop
ldp_done:
    // trf: [sx, 0, 0, -sx, -bbox0, bbox3] (downward Y, offsets 0)
    ldr d0, [x28, #0]
    str d0, [x28, #32]
    str xzr, [x28, #40]
    str xzr, [x28, #48]
    fneg d0, d0
    str d0, [x28, #56]
    ldrsw x9, [x28, #16]
    scvtf d0, x9
    fneg d0, d0
    str d0, [x28, #64]
    ldrsw x9, [x28, #28]
    scvtf d0, x9
    str d0, [x28, #72]
    add x0, x28, #32
    mov x1, x21
    mov w2, w26
    mov w3, w24
    bl ttf_render_outline
    cmn x0, #1
    b.eq fr_err
    mov x0, xzr
    b fr_ret
fr_empty:
    adrp x9, g_ttf_w
    add x9, x9, :lo12:g_ttf_w
    str wzr, [x9]
    adrp x9, g_ttf_h
    add x9, x9, :lo12:g_ttf_h
    str wzr, [x9]
    adrp x9, g_ttf_top
    add x9, x9, :lo12:g_ttf_top
    str wzr, [x9]
    mov x0, xzr
    b fr_ret
fr_err:
    mov x0, #-1
fr_ret:
    add sp, sp, #128
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_ttf_kern(w0 = left glyph, w1 = right glyph, w2 = pixel_size) -> d0
// kern advance shift in px. Mirrors schrift kern table walk (including
// its offset advance); malformed/absent table yields 0.
.global fb_ttf_kern
.type fb_ttf_kern, @function
fb_ttf_kern:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #32                  // xshift@0 yshift@8
    mov x28, sp
    str xzr, [x28, #0]
    str xzr, [x28, #8]
    mov w19, w0
    mov w20, w1
    mov w21, w2
    adrp x9, g_ttf_tab_kern
    add x9, x9, :lo12:g_ttf_tab_kern
    ldr w22, [x9]                    // offset
    cmn w22, #1
    b.eq kern_done
    mov w0, w22
    mov w1, #4
    bl ttf_safe
    cbz w0, kern_done
    mov w0, w22
    bl ttf_u16
    cbnz w0, kern_done               // version must be 0
    add w0, w22, #2
    bl ttf_u16
    mov w23, w0                      // numTables
    add w22, w22, #4
kern_loop:
    cbz w23, kern_done
    mov w0, w22
    mov w1, #6
    bl ttf_safe
    cbz w0, kern_done
    mov w0, w22
    add w0, w0, #2
    bl ttf_u16
    mov w24, w0                      // length
    add w0, w22, #4
    bl ttf_u8
    mov w25, w0                      // format
    add w0, w22, #5
    bl ttf_u8
    mov w26, w0                      // flags
    add w22, w22, #6
    cmp w25, #0
    b.ne kern_next
    tst w26, #1
    b.eq kern_next
    tst w26, #2
    b.ne kern_next
    mov w0, w22
    mov w1, #8
    bl ttf_safe
    cbz w0, kern_done
    mov w0, w22
    bl ttf_u16
    mov x27, x0                      // numPairs
    add w22, w22, #8
    mov w0, w22
    mov x1, x27
    lsl x1, x1, #2                   // 4*numPairs
    mov x13, x27
    lsl x13, x13, #1                 // 2*numPairs
    add x1, x1, x13                  // 6*numPairs
    mov w1, w1
    bl ttf_safe
    cbz w0, kern_done
    // binary search key = (left<<16)|right over u32 BE pair keys
    lsl w27, w19, #16
    orr w27, w27, w20
    mov x9, xzr                      // lo
    mov x10, x27                     // hi = numPairs (x27 currently numPairs)
kern_search:
    cmp x9, x10
    b.hs kern_next
    add x11, x9, x10
    lsr x11, x11, #1                 // mid
    mov x12, x11
    mov x13, #6
    mul x12, x12, x13
    mov w0, w22
    add w0, w0, w12
    stp x9, x10, [sp, #-16]!
    str x11, [sp, #-16]!
    bl ttf_u32
    ldr x11, [sp], #16
    ldp x9, x10, [sp], #16
    cmp w27, w0
    b.lo kern_hi
    b.hi kern_lo
    // found at mid (x11): value = i16(off + mid*6 + 4)
    mov x12, x11
    mov x13, #6
    mul x12, x12, x13
    mov w0, w22
    add w0, w0, w12
    add w0, w0, #4
    bl ttf_i16
    scvtf d0, x0
    tst w26, #4
    b.ne kern_yshift
    ldr d1, [x28, #0]
    fadd d1, d1, d0
    str d1, [x28, #0]
    b kern_next
kern_yshift:
    ldr d1, [x28, #8]
    fadd d1, d1, d0
    str d1, [x28, #8]
    b kern_next
kern_lo:
    add x9, x11, #1
    b kern_search
kern_hi:
    mov x10, x11
    b kern_search
kern_next:
    add w22, w22, w24                // offset += length (schrift-compatible)
    sub w23, w23, #1
    b kern_loop
kern_done:
    ldr d0, [x28, #0]                // xshift (font units)
    adrp x9, g_ttf_upem
    add x9, x9, :lo12:g_ttf_upem
    ldr w9, [x9]
    scvtf d1, x9
    fdiv d0, d0, d1
    scvtf d1, x21
    fmul d0, d0, d1
    add sp, sp, #32
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ttf_blit_alpha(x0 = dstx, x1 = dsty, x2 = img, w3 = w, w4 = h,
//                w5 = fg, w6 = bg)
// Alpha-blit a rendered glyph (tight rows). bg == 0 blends over the
// destination and skips alpha==0; bg != 0 blends over bg (opaque).
// Preserves x19-x28.
.global ttf_blit_alpha
.type ttf_blit_alpha, @function
ttf_blit_alpha:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #16                  // [sp]=row_ptr
    mov x19, x0                      // dstx
    mov x20, x1                      // dsty
    mov x21, x2                      // img
    mov w22, w3                      // w
    mov w23, w4                      // h
    mov w24, w5                      // fg
    mov w25, w6                      // bg
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x27, [x9]
    cbz x27, tba_done
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w26, [x9]                    // fb_w
    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w28, [x9]                    // fb_h
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr x9, [x9]
    str x9, [sp, #8]                 // stride saved on stack
    mov w9, wzr                      // dy
tba_row:
    cmp w9, w23
    b.hs tba_done
    mov x11, x20
    add x11, x11, x9                 // py
    cmp x11, x28
    b.hs tba_next_row
    ldr x10, [sp, #8]                // stride
    mul x12, x11, x10
    add x12, x12, x27
    str x12, [sp, #0]                // row_ptr
    mov w12, wzr                     // dx
tba_col:
    cmp w12, w22
    b.hs tba_next_row
    mov x11, x19
    add x11, x11, x12                // px
    cmp x11, x26
    b.hs tba_next_col
    mov x13, x9
    mul x13, x13, x22
    add x13, x13, x12                // src idx = dy*w+dx
    ldrb w14, [x21, x13]
    cbz w14, tba_alpha0
    cmp w14, #255
    b.eq tba_store_fg
    mov w15, #256
    sub w15, w15, w14                // inv = 256-a
    cbnz w25, tba_have_base
    ldr x13, [sp, #0]
    ldr w13, [x13, x11, lsl #2]
    b tba_blend
tba_have_base:
    mov w13, w25
tba_blend:
    lsr w10, w24, #16
    and w10, w10, #255
    mul w10, w10, w14
    lsr w17, w13, #16
    and w17, w17, #255
    mul w17, w17, w15
    add w10, w10, w17
    lsr w10, w10, #8                 // R
    lsr w17, w24, #8
    and w17, w17, #255
    mul w17, w17, w14
    lsr w16, w13, #8
    and w16, w16, #255
    mul w16, w16, w15
    add w17, w17, w16
    lsr w17, w17, #8                 // G
    and w18, w24, #255
    mul w18, w18, w14
    and w16, w13, #255
    mul w16, w16, w15
    add w18, w18, w16
    lsr w18, w18, #8                 // B
    movz w13, #0xFF00, lsl #16
    orr w13, w13, w10, lsl #16
    orr w13, w13, w17, lsl #8
    orr w13, w13, w18
    ldr x13, [sp, #0]
    str w13, [x13, x11, lsl #2]
    b tba_next_col
tba_alpha0:
    cbz w25, tba_next_col
    ldr x13, [sp, #0]
    str w25, [x13, x11, lsl #2]
    b tba_next_col
tba_store_fg:
    ldr x13, [sp, #0]
    str w24, [x13, x11, lsl #2]
tba_next_col:
    add w12, w12, #1
    b tba_col
tba_next_row:
    add w9, w9, #1
    b tba_row
tba_done:
    add sp, sp, #16
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret






