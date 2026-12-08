// drivers/fb_ui.S — Diagnostic console capture & Slab-Metro tile dashboard (#38 / docs/gui-spec.md).
//
// Captures every character passed to uart_putc into a 28x52 ring buffer (works
// without a serial cable) and renders the Slab-Metro diagnostic screen to g_fb_base
// using RGBA8888 little-endian (0xAABBGGRR) tokens.

.equ CON_COLS,       52
.equ CON_ROWS,       28
.equ CON_ROW_STRIDE, 64              // power-of-2 stride for fast row indexing

// Design tokens from docs/gui-spec.md encoded as little-endian RGBA8888 (0xAABBGGRR):
.equ COL_INK,        0xFF141414      // #141414
.equ COL_PAPER,      0xFFE8F0F3      // #F3F0E8
.equ COL_MUTED,      0xFFBCC5C9      // #C9C5BC
.equ COL_ORANGE,     0xFF2B6AFF      // #FF6A2B
.equ COL_LILAC,      0xFFFFB8C8      // #C8B8FF
.equ COL_LIME,       0xFF5EFFDF      // #DFFF5E
.equ COL_SKY,        0xFFFFD47F      // #7FD4FF
.equ COL_CARD,       0xFF1E1E1E      // #1E1E1E

.macro LOAD_U32 reg, val
    movz \reg, #((\val) >> 16) & 0xFFFF, lsl #16
    movk \reg, #(\val) & 0xFFFF
.endm

.section .bss
.balign 8
.global g_con_buf
g_con_buf:
    .zero (CON_ROWS * CON_ROW_STRIDE)
.global g_con_head
g_con_head:
    .zero 4
.global g_con_count
g_con_count:
    .zero 4
.global g_con_cur_row
g_con_cur_row:
    .zero 4
.global g_con_col
g_con_col:
    .zero 4

.section .text
.align 4

// con_advance_row — helper macro/internal for fb_console_putc (clobbers x9-x15)
.type con_newline, @function
con_newline:
    adrp x9, g_con_cur_row
    add x9, x9, :lo12:g_con_cur_row
    ldr w10, [x9]
    add w10, w10, #1
    cmp w10, #CON_ROWS
    b.lo 1f
    sub w10, w10, #CON_ROWS
1:
    str w10, [x9]

    adrp x11, g_con_col
    add x11, x11, :lo12:g_con_col
    str wzr, [x11]

    // Clear new line head byte
    adrp x12, g_con_buf
    add x12, x12, :lo12:g_con_buf
    lsl x13, x10, #6
    strb wzr, [x12, x13]

    // Update count (max CON_ROWS) & head when full
    adrp x11, g_con_count
    add x11, x11, :lo12:g_con_count
    ldr w12, [x11]
    cbnz w12, 2f
    mov w12, #1                      // first newline starts row 1 (count was 0 -> now 2)
2:
    cmp w12, #CON_ROWS
    b.hs 3f
    add w12, w12, #1
    str w12, [x11]
    ret
3:
    adrp x11, g_con_head
    add x11, x11, :lo12:g_con_head
    ldr w12, [x11]
    add w12, w12, #1
    cmp w12, #CON_ROWS
    b.lo 4f
    sub w12, w12, #CON_ROWS
4:
    str w12, [x11]
    ret

// fb_console_putc(w0 = ch) — capture character into diagnostic console ring.
// Strict leaf contract: preserves x1-x8 and x19-x30; clobbers only x0, x9-x15.
.global fb_console_putc
.type fb_console_putc, @function
fb_console_putc:
    and w0, w0, #0xff
    cmp w0, #0x0d                    // '\r'
    b.ne 1f
    adrp x9, g_con_col
    add x9, x9, :lo12:g_con_col
    str wzr, [x9]
    ret
1:
    cmp w0, #0x0a                    // '\n'
    b.eq con_newline
    cmp w0, #0x08                    // '\b'
    b.ne 2f
    adrp x9, g_con_col
    add x9, x9, :lo12:g_con_col
    ldr w10, [x9]
    cbz w10, 9f
    sub w10, w10, #1
    str w10, [x9]
    adrp x11, g_con_cur_row
    add x11, x11, :lo12:g_con_cur_row
    ldr w12, [x11]
    adrp x13, g_con_buf
    add x13, x13, :lo12:g_con_buf
    lsl x12, x12, #6
    add x13, x13, x12
    strb wzr, [x13, x10]
9:
    ret
2:
    // Ignore other control bytes
    cmp w0, #0x20
    b.lo 9b
    cmp w0, #0x7e
    b.hi 9b

    // Ensure g_con_count >= 1 on first character
    adrp x9, g_con_count
    add x9, x9, :lo12:g_con_count
    ldr w10, [x9]
    cbnz w10, 3f
    mov w10, #1
    str w10, [x9]
3:
    adrp x9, g_con_col
    add x9, x9, :lo12:g_con_col
    ldr w10, [x9]
    cmp w10, #CON_COLS
    b.lo 4f
    // Line wrap cleanly
    stp x0, x30, [sp, #-16]!
    bl con_newline
    ldp x0, x30, [sp], #16
    adrp x9, g_con_col
    add x9, x9, :lo12:g_con_col
    ldr w10, [x9]
4:
    adrp x11, g_con_cur_row
    add x11, x11, :lo12:g_con_cur_row
    ldr w12, [x11]
    adrp x13, g_con_buf
    add x13, x13, :lo12:g_con_buf
    lsl x12, x12, #6
    add x13, x13, x12
    strb w0, [x13, x10]
    add w10, w10, #1
    strb wzr, [x13, x10]
    str w10, [x9]
    ret

// ui_kv_hex(x0 = x, x1 = y, x2 = label, x3 = val, w4 = digits) — draw "LABEL" + hex in COL_INK
.type ui_kv_hex, @function
ui_kv_hex:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                      // x
    mov x20, x1                      // y
    mov x21, x3                      // val
    mov w22, w4                      // digits

    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text

    add x0, x19, #96                 // 6 chars * 16 px
    mov x1, x20
    mov x2, x21
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    mov w6, w22
    bl fb_draw_hex

    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ui_kv_dec(x0 = x, x1 = y, x2 = label, x3 = val) — draw "LABEL" + dec in COL_INK
.type ui_kv_dec, @function
ui_kv_dec:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    stp x3, xzr, [sp, #-16]!

    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text

    ldp x2, xzr, [sp], #16
    add x0, x19, #96
    mov x1, x20
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_dec

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_ui_render() — Render Slab-Metro diagnostic dashboard and flush to display.
.global fb_ui_render
.type fb_ui_render, @function
fb_ui_render:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x9, [x9]
    cbz x9, ui_done

    // 1. Background fill: ink (#141414)
    LOAD_U32 w0, COL_INK
    bl fb_clear

    // 2. Top Status Strip (y=0..84)
    mov x0, #0
    mov x1, #82
    mov x2, #1440
    mov x3, #3
    LOAD_U32 w4, COL_MUTED
    bl fb_rect

    mov x0, #48
    mov x1, #28
    adr x2, ui_top_left
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #1008
    mov x1, #28
    adr x2, ui_top_right
    LOAD_U32 w3, COL_LIME
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    // 3. Panorama Hero
    mov x0, #48
    mov x1, #104
    adr x2, ui_hero_title
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #7
    bl fb_draw_text

    mov x0, #48
    mov x1, #176
    adr x2, ui_hero_sub
    LOAD_U32 w3, COL_MUTED
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    // 4. Pinned AINA Harness Bar (y=248..360)
    mov x0, #48
    mov x1, #248
    mov x2, #1344
    mov x3, #112
    LOAD_U32 w4, COL_PAPER
    bl fb_rect

    mov x0, #48
    mov x1, #248
    mov x2, #22
    mov x3, #112
    LOAD_U32 w4, COL_ORANGE
    bl fb_rect

    // Check if resident LLM SHM at 0x58000000 has live telemetry (magic="AINA" && req_cnt>0)
    movz x24, #0x5800, lsl #16
    ldr w9, [x24, #0x00]
    movz w10, #0x4E41
    movk w10, #0x4149, lsl #16
    cmp w9, w10
    b.ne ui_harness_static
    ldr w9, [x24, #0x1C]
    cbz w9, ui_harness_static

    mov x0, #88
    mov x1, #268
    adr x2, ui_llm_live
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #400
    mov x1, #268
    add x2, x24, #0xC0               // shm_action
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #760
    mov x1, #268
    ldr w2, [x24, #0x08]             // shm_tokens_per_s
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_dec

    mov x0, #920
    mov x1, #268
    adr x2, ui_llm_toks
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #88
    mov x1, #314
    add x2, x24, #0x60               // shm_reply
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text
    b ui_harness_done

ui_harness_static:
    mov x0, #88
    mov x1, #268
    adr x2, ui_harness_1
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #88
    mov x1, #314
    adr x2, ui_harness_2
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text
ui_harness_done:

    // 5. Metro Tiles Row 1 (y=384, h=324)
    // Left tile: CORE / BOOT (orange)
    mov x0, #48
    mov x1, #384
    mov x2, #656
    mov x3, #324
    LOAD_U32 w4, COL_ORANGE
    bl fb_rect

    mov x0, #72
    mov x1, #404
    adr x2, ui_t1_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    adrp x9, g_dtb_addr
    add x9, x9, :lo12:g_dtb_addr
    ldr x3, [x9]
    mov x0, #72
    mov x1, #460
    adr x2, ui_lbl_dtb
    mov w4, #16
    bl ui_kv_hex

    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x3, [x9]
    mov x0, #72
    mov x1, #500
    adr x2, ui_lbl_fb
    mov w4, #8
    bl ui_kv_hex

    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w3, [x9]
    mov x0, #72
    mov x1, #540
    adr x2, ui_lbl_w
    bl ui_kv_dec

    adrp x9, g_fb_height
    add x9, x9, :lo12:g_fb_height
    ldr w3, [x9]
    mov x0, #360
    mov x1, #540
    adr x2, ui_lbl_h
    bl ui_kv_dec

    mrs x3, mpidr_el1
    mov x0, #72
    mov x1, #580
    adr x2, ui_lbl_mpid
    mov w4, #8
    bl ui_kv_hex

    adrp x9, g_fb_ovl_en
    add x9, x9, :lo12:g_fb_ovl_en
    ldr w3, [x9]
    mov x0, #72
    mov x1, #620
    adr x2, ui_lbl_ovl
    mov w4, #4
    bl ui_kv_hex

    adrp x9, g_fb_source
    add x9, x9, :lo12:g_fb_source
    ldr w3, [x9]
    mov x0, #360
    mov x1, #620
    adr x2, ui_lbl_src
    bl ui_kv_dec

    // Right tile: IRQ / TIMER (sky)
    mov x0, #736
    mov x1, #384
    mov x2, #656
    mov x3, #324
    LOAD_U32 w4, COL_SKY
    bl fb_rect

    mov x0, #760
    mov x1, #404
    adr x2, ui_t2_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    adrp x9, g_timer_freq
    add x9, x9, :lo12:g_timer_freq
    ldr x3, [x9]
    mov x0, #760
    mov x1, #460
    adr x2, ui_lbl_freq
    bl ui_kv_dec

    bl timer_uptime_ms
    mov x3, x0
    mov x0, #760
    mov x1, #500
    adr x2, ui_lbl_up
    bl ui_kv_dec

    adrp x9, g_irq_counter
    add x9, x9, :lo12:g_irq_counter
    ldr x3, [x9]
    mov x0, #760
    mov x1, #540
    adr x2, ui_lbl_irqs
    bl ui_kv_dec

    adrp x9, g_tick_counter
    add x9, x9, :lo12:g_tick_counter
    ldr x3, [x9]
    mov x0, #760
    mov x1, #580
    adr x2, ui_lbl_tick
    bl ui_kv_dec

    adrp x9, g_task_count
    add x9, x9, :lo12:g_task_count
    ldr w3, [x9]
    mov x0, #760
    mov x1, #620
    adr x2, ui_lbl_task
    bl ui_kv_dec

    // 6. Metro Tiles Row 2 (y=732, h=324)
    // Left tile: MEMORY / MMU (lilac)
    mov x0, #48
    mov x1, #732
    mov x2, #656
    mov x3, #324
    LOAD_U32 w4, COL_LILAC
    bl fb_rect

    mov x0, #72
    mov x1, #752
    adr x2, ui_t3_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #72
    mov x1, #808
    adr x2, ui_mem_1
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text

    mov x0, #72
    mov x1, #848
    adr x2, ui_mem_2
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text

    mov x0, #72
    mov x1, #888
    adr x2, ui_mem_3
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text

    mov x0, #72
    mov x1, #928
    adr x2, ui_mem_4
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text

    adrp x9, g_fb_dtb_fb
    add x9, x9, :lo12:g_fb_dtb_fb
    ldr x3, [x9]
    mov x0, #72
    mov x1, #968
    adr x2, ui_lbl_dtbf
    mov w4, #8
    bl ui_kv_hex

    // Right tile: eMMC / MSDC0 (lime)
    mov x0, #736
    mov x1, #732
    mov x2, #656
    mov x3, #324
    LOAD_U32 w4, COL_LIME
    bl fb_rect

    mov x0, #760
    mov x1, #752
    adr x2, ui_t4_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

#ifdef PLATFORM_MT6795
    adrp x9, g_mmc_initialized
    add x9, x9, :lo12:g_mmc_initialized
    ldr x3, [x9]
    mov x0, #760
    mov x1, #808
    adr x2, ui_lbl_init
    bl ui_kv_dec

    adrp x9, g_mmc_rca
    add x9, x9, :lo12:g_mmc_rca
    ldr w3, [x9]
    mov x0, #1060
    mov x1, #808
    adr x2, ui_lbl_rca
    mov w4, #4
    bl ui_kv_hex

    adrp x9, g_mmc_block_size
    add x9, x9, :lo12:g_mmc_block_size
    ldr w3, [x9]
    mov x0, #760
    mov x1, #848
    adr x2, ui_lbl_blks
    bl ui_kv_dec

    adrp x9, g_mmc_capacity_blocks
    add x9, x9, :lo12:g_mmc_capacity_blocks
    ldr x3, [x9]
    mov x0, #760
    mov x1, #888
    adr x2, ui_lbl_caps
    bl ui_kv_dec

    movz x1, #0x1123, lsl #16        // MSDC0_CFG (0x11230000) via guarded peek32
    bl peek32
    mov x3, x0
    mov x0, #760
    mov x1, #928
    adr x2, ui_lbl_cfg
    mov w4, #8
    bl ui_kv_hex

    movz x1, #0x1123, lsl #16
    movk x1, #0x002C                 // SDC_STS (0x1123002C) via guarded peek32
    bl peek32
    mov x3, x0
    mov x0, #760
    mov x1, #968
    adr x2, ui_lbl_sts
    mov w4, #8
    bl ui_kv_hex
#else
    mov x0, #760
    mov x1, #808
    adr x2, ui_mmc_qemu
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #2
    bl fb_draw_text
#endif

    // 7. Diagnostic Console Slab (x=48, y=1080, w=1344, h=1168)
    mov x0, #48
    mov x1, #1080
    mov x2, #1344
    mov x3, #1168
    LOAD_U32 w4, COL_CARD
    bl fb_rect

    mov x0, #48
    mov x1, #1080
    mov x2, #1344
    mov x3, #1168
    mov w4, #3
    LOAD_U32 w5, COL_PAPER
    bl fb_rect_outline

    mov x0, #48
    mov x1, #1080
    mov x2, #1344
    mov x3, #56
    LOAD_U32 w4, COL_ORANGE
    bl fb_rect

    mov x0, #72
    mov x1, #1096
    adr x2, ui_con_hdr
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    // Render captured console lines (scale 3, row step 36 px)
    adrp x9, g_con_head
    add x9, x9, :lo12:g_con_head
    ldr w19, [x9]                    // head
    adrp x9, g_con_count
    add x9, x9, :lo12:g_con_count
    ldr w20, [x9]                    // count
    cmp w20, #CON_ROWS
    b.ls 1f
    mov w20, #CON_ROWS
1:
    mov w21, #0                      // i = 0
    adrp x22, g_con_buf
    add x22, x22, :lo12:g_con_buf
ui_con_loop:
    cmp w21, w20
    b.hs ui_con_done
    add w9, w19, w21
    cmp w9, #CON_ROWS
    b.lo 2f
    sub w9, w9, #CON_ROWS
2:
    lsl x9, x9, #6
    add x2, x22, x9                  // line string ptr
    mov x0, #72
    mov w10, #36
    mul w10, w21, w10
    add x1, x10, #1154               // y = 1154 + i * 36
    LOAD_U32 w3, COL_PAPER
    mov w4, #0
    mov w5, #3
    bl fb_draw_text
    add w21, w21, #1
    b ui_con_loop
ui_con_done:

    // 8. Bottom Lumen Accordion Tabs (y=2272..2516)
    mov x0, #48
    mov x1, #2272
    mov x2, #1344
    mov x3, #76
    LOAD_U32 w4, COL_LILAC
    bl fb_rect
    mov x0, #76
    mov x1, #2298
    adr x2, ui_tab_1
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #48
    mov x1, #2356
    mov x2, #1344
    mov x3, #76
    LOAD_U32 w4, COL_LIME
    bl fb_rect
    mov x0, #76
    mov x1, #2382
    adr x2, ui_tab_2
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    mov x0, #48
    mov x1, #2440
    mov x2, #1344
    mov x3, #76
    LOAD_U32 w4, COL_PAPER
    bl fb_rect
    mov x0, #76
    mov x1, #2466
    adr x2, ui_tab_3
    LOAD_U32 w3, COL_INK
    mov w4, #0
    mov w5, #3
    bl fb_draw_text

    // 9. Flush D-cache & trigger display pipeline
    bl fb_flush

ui_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
ui_top_left:   .asciz "ainaos v0.1"
ui_top_right:  .asciz "MT6795  3GB  EL1"
ui_hero_title: .asciz "ainaos"
ui_hero_sub:   .asciz "slab-metro silicon diagnostics"
ui_harness_1:  .asciz "AINA HARNESS: READY (LLM STAGE NEXT)"
ui_harness_2:  .asciz "WDT:OFF  MMU:ON  GIC:32B  FB:RGBA8888"
ui_llm_live:   .asciz "AINA: READY"
ui_llm_toks:   .asciz "TOK/S"
ui_t1_hdr:     .asciz "CORE / BOOT"
ui_t2_hdr:     .asciz "IRQ / TIMER"
ui_t3_hdr:     .asciz "MEMORY / MMU"
ui_t4_hdr:     .asciz "eMMC / MSDC0"
ui_lbl_dtb:    .asciz "DTB : "
ui_lbl_fb:     .asciz "FB  : "
ui_lbl_w:      .asciz "W   : "
ui_lbl_h:      .asciz "H   : "
ui_lbl_mpid:   .asciz "MPID: "
ui_lbl_ovl:    .asciz "OVL : "
ui_lbl_src:    .asciz "SRC : "
ui_lbl_freq:   .asciz "FREQ: "
ui_lbl_up:     .asciz "UP  : "
ui_lbl_irqs:   .asciz "IRQS: "
ui_lbl_tick:   .asciz "TICK: "
ui_lbl_task:   .asciz "TASK: "
ui_mem_1:      .asciz "MMU : 1GB BLOCKS (TTBR0)"
ui_mem_2:      .asciz "RAM : 40000000..EBFFFFFF"
ui_mem_3:      .asciz "HIGH: F0200000..F1FBFFFF"
ui_mem_4:      .asciz "VRAM: EC000000..FFFFFFFF"
ui_lbl_dtbf:   .asciz "DTBF: "
ui_lbl_init:   .asciz "INIT: "
ui_lbl_rca:    .asciz "RCA : "
ui_lbl_blks:   .asciz "BLK : "
ui_lbl_caps:   .asciz "CAPS: "
ui_lbl_cfg:    .asciz "CFG : "
ui_lbl_sts:    .asciz "STS : "
ui_mmc_qemu:   .asciz "HOST: QEMU VIRT (NO MSDC0)"
ui_con_hdr:    .asciz "CONSOLE / BOOT LOG"
ui_tab_1:      .asciz "CAPTURE   Camera / Audio (stub)"
ui_tab_2:      .asciz "TOOLS     Notes / Shell / AINA-FS"
ui_tab_3:      .asciz "SYSTEM    Phone / WiFi / Fingerprint"
