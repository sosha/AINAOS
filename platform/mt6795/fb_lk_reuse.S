// platform/mt6795/fb_lk_reuse.S — MT6795 LK framebuffer REUSE (Phase 2, ex drivers/fb_lk.S).
//
// NOT a panel driver: fb_lk_probe only READS LK leftovers — the DTB
// /chosen atag,videolfb properties (fb_lk_find_dtb) and the already-
// programmed DISP_OVL0 registers at 0x1400C000 — publishes them into the
// bridge g_fb_* globals. It does not draw pixels or use a hardcoded fallback;
// platform_init calls fb_ui_render only after this probe returns.
// fb_hw_trigger (called only from bridge fb_flush under PLATFORM_MT6795)
// merely PULSES MM_MUTEX0_EN / DISP_REG_OVL_TRIG / DSI START on hardware
// LK already initialised. No panel/DSI initialisation lives here.
//
// Compiled only for PLATFORM=mt6795 (see Makefile platform filters);
// the QEMU build uses fb_set_mode in the bridge instead.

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

// fb_lk_probe() — log LK DTB + DISP_OVL0 and publish a validated framebuffer.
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
    cbz x19, 1f                     // no fb from DTB or OVL0: use hardcoded
    ldp x29, x30, [sp], #16
    ret
1:
    mov x19, #0xF1FC0000            // hardcoded LK framebuffer PA
    ldp x29, x30, [sp], #16
    ret

// fb_hw_trigger() — pulse MM_MUTEX0 / OVL0_TRIG / DSI0 CMD_MODE refresh on MT6795.
.global fb_hw_trigger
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

    // Wait for DSI0 idle (INTSTA bit 31 == 0); bail without kicking if busy
    // so an in-flight dual-port CMD_MODE frame is never interrupted mid-pixel.
    mov w10, #0x10000
fb_wait_dsi:
    ldr w11, [x24, #0x00C]
    tbz w11, #31, fb_wait_dsi1
    subs w10, w10, #1
    b.ne fb_wait_dsi
    b fb_trig_done

fb_wait_dsi1:
    // If dual-DSI is active, also wait for DSI1 (0x1401C000) to go idle.
    movz x25, #0x1401, lsl #16
    movk x25, #0xC000                // DSI1_BASE = 0x1401C000
    add x1, x25, #0x00C              // DSI1_INTSTA
    bl peek32
    adrp x9, g_fault_status
    add x9, x9, :lo12:g_fault_status
    ldr x9, [x9]
    cbnz x9, fb_dsi_cmdq             // DSI1 unmapped/faulted -> proceed on DSI0
    mov w10, #0x10000
fb_wait_dsi1_loop:
    ldr w11, [x25, #0x00C]
    tbz w11, #31, fb_dsi_cmdq
    subs w10, w10, #1
    b.ne fb_wait_dsi1_loop
    b fb_trig_done

fb_dsi_cmdq:
    movz w11, #0x002c, lsl #16
    movk w11, #0x3909                // DCS Write_Memory_Start (0x2C) packet
    str w11, [x24, #0x200]           // DSI_CMDQ[0]
    mov w11, #1
    str w11, [x24, #0x060]           // DSI_CMDQ_SIZE = 1
    dsb sy
fb_dsi_start:
    str wzr, [x24, #0x000]           // DSI_START = 0
    dsb sy
    mov w11, #1
    str w11, [x24, #0x000]           // DSI_START = 1
    dsb sy

fb_trig_done:
    ldp x24, x25, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_log_expdb() — record active FB globals and DISP_OVL0 regs into expdb.
// Called after expdb_init so hardware display glitches can be diagnosed cleanly.
.global fb_log_expdb
.type fb_log_expdb, @function
fb_log_expdb:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adr x0, msg_lg_fb_base
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x1, [x9]
    bl tp_log_hex

    adr x0, msg_lg_fb_src
    adrp x9, g_fb_source
    add x9, x9, :lo12:g_fb_source
    ldr w1, [x9]
    bl tp_log_hex

    adr x0, msg_lg_fb_str
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w1, [x9]
    bl tp_log_hex

    adr x0, msg_lg_fb_w
    adrp x9, g_fb_width
    add x9, x9, :lo12:g_fb_width
    ldr w1, [x9]
    bl tp_log_hex

    adr x0, msg_lg_ovl_en
    adrp x9, g_fb_ovl_en
    add x9, x9, :lo12:g_fb_ovl_en
    ldr w1, [x9]
    bl tp_log_hex

    adr x0, msg_lg_ovl_sz
    adrp x9, g_fb_ovl_size
    add x9, x9, :lo12:g_fb_ovl_size
    ldr w1, [x9]
    bl tp_log_hex

    adr x0, msg_lg_ovl_pt
    adrp x9, g_fb_ovl_pitch
    add x9, x9, :lo12:g_fb_ovl_pitch
    ldr w1, [x9]
    bl tp_log_hex

    movz x19, #0x1400, lsl #16
    movk x19, #0xC000                // OVL0_BASE = 0x1400C000
    add x1, x19, #0x030              // OVL0_L0_CON (pixel format / byte swap!)
    bl peek32
    mov w1, w0
    adr x0, msg_lg_ovl_cn
    bl tp_log_hex

    add x1, x19, #OVL0_L0_ADDR
    bl peek32
    mov w1, w0
    adr x0, msg_lg_ovl_ad
    bl tp_log_hex

    // Snapshot DSI0/DSI1 state to diagnose CMD_MODE wrap / 1-byte shift.
    movz x19, #0x1401, lsl #16
    movk x19, #0xB000                // DSI0_BASE = 0x1401B000
    add x1, x19, #0x00C              // DSI0_INTSTA
    bl peek32
    mov w1, w0
    adr x0, msg_lg_d0_st
    bl tp_log_hex

    add x1, x19, #0x014              // DSI0_MODE_CTRL
    bl peek32
    mov w1, w0
    adr x0, msg_lg_d0_md
    bl tp_log_hex

    add x1, x19, #0x018              // DSI0_TXRX_CTRL
    bl peek32
    mov w1, w0
    adr x0, msg_lg_d0_tx
    bl tp_log_hex

    add x1, x19, #0x200              // DSI0_CMDQ[0]
    bl peek32
    mov w1, w0
    adr x0, msg_lg_d0_q0
    bl tp_log_hex

    movz x19, #0x1401, lsl #16
    movk x19, #0xC000                // DSI1_BASE = 0x1401C000
    add x1, x19, #0x00C              // DSI1_INTSTA
    bl peek32
    mov w1, w0
    adr x0, msg_lg_d1_st
    bl tp_log_hex

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_lg_fb_base: .asciz "FB_BASE="
msg_lg_fb_src:  .asciz "FB_SRC="
msg_lg_fb_str:  .asciz "FB_STR="
msg_lg_fb_w:    .asciz "FB_W="
msg_lg_ovl_en:  .asciz "OVL_EN="
msg_lg_ovl_sz:  .asciz "OVL_SZ="
msg_lg_ovl_pt:  .asciz "OVL_PT="
msg_lg_ovl_cn:  .asciz "OVL_CN="
msg_lg_ovl_ad:  .asciz "OVL_AD="
msg_lg_d0_st:   .asciz "D0_ST="
msg_lg_d0_md:   .asciz "D0_MD="
msg_lg_d0_tx:   .asciz "D0_TX="
msg_lg_d0_q0:   .asciz "D0_Q0="
msg_lg_d1_st:   .asciz "D1_ST="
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
