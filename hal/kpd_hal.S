// hal/kpd_hal.S — MT6795 Hardware Keypad driver, software debounce, and UI nav (#46).
//
// Targets KP@0x10010000 (KP_STA=0x00, KP_MEM1..5=0x04..0x14, KP_EN=0x24) from
// MT6795 hal_priv_kpd.h. On QEMU (no KP block), supports deterministic key state
// injection via kpd_inject() for automated CI verification.

.equ KP_BASE,         0x10010000
.equ KP_STA,          0x00
.equ KP_MEM1,         0x04
.equ KP_MEM2,         0x08
.equ KP_EN,           0x24

.equ KPD_DEBOUNCE_MS, 30
.equ KPD_LONG_MS,     600

.equ KPD_EVT_NONE,    0
.equ KPD_EVT_NEXT,    1              // Vol Down / Next focus
.equ KPD_EVT_PREV,    2              // Vol Up / Cycle drawer or activate
.equ KPD_EVT_SELECT,  3              // Activate focused tile / unlock
.equ KPD_EVT_LONG,    4              // Long press (>= 600 ms, one-shot)

.section .bss
.balign 8
.global g_kpd_inited
g_kpd_inited:     .zero 4
g_kpd_mock_mask:  .zero 4            // active-high injected bitmask for host/QEMU tests
g_kpd_raw_prev:   .zero 4
g_kpd_deb_mask:   .zero 4
g_kpd_long_sent:  .zero 4
.balign 8
g_kpd_change_ms:  .zero 8
g_kpd_press_ms:   .zero 8
g_kpd_evt_count:  .zero 8

.section .text
.align 4

// kpd_init() — enable MT6795 keypad matrix scanner (safe no-op on QEMU)
.global kpd_init
.type kpd_init, @function
kpd_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adrp x9, g_kpd_inited
    add x9, x9, :lo12:g_kpd_inited
    mov w10, #1
    str w10, [x9]

#ifdef PLATFORM_MT6795
    // Ungate KP clock first: MT_CG_INFRA_KP is INFRA bit 16 (enum 48-32;
    // infracfg_ao @0x10001000, PDN_CLR +0x44) [mt_clkmgr.h / mt_clkmgr_64.c,
    // stock kernel zip]. Without it the matrix scanner never runs and
    // KP_MEM keeps LK-era values (keys appear dead).
    movz x9, #0x1000, lsl #16        // INFRACFG_AO 0x10001000
    mov w10, #0x10000                // 1 << 16 = MT_CG_INFRA_KP mask
    str w10, [x9, #0x44]             // INFRA_PDN_CLR: write mask = ungate
    dsb sy
    movz x9, #(KP_BASE >> 16), lsl #16
    mov w10, #1
    str w10, [x9, #KP_EN]
    dsb sy
#endif

    ldp x29, x30, [sp], #16
    ret

// kpd_read_raw() -> w0 = active-high pressed key bitmask (bits 0..15 KP_MEM1, 16..31 KP_MEM2)
.global kpd_read_raw
.type kpd_read_raw, @function
kpd_read_raw:
    adrp x9, g_kpd_mock_mask
    add x9, x9, :lo12:g_kpd_mock_mask
    ldr w0, [x9]
#ifdef PLATFORM_MT6795
    movz x10, #(KP_BASE >> 16), lsl #16
    ldr w11, [x10, #KP_MEM1]
    and w11, w11, #0xFFFF
    mvn w11, w11
    and w11, w11, #0xFFFF
    ldr w12, [x10, #KP_MEM2]
    and w12, w12, #0xFFFF
    mvn w12, w12
    and w12, w12, #0xFFFF
    orr w11, w11, w12, lsl #16
    orr w0, w0, w11
#endif
    ret

// kpd_inject(w0 = active-high pressed mask) — test/QEMU key injector
.global kpd_inject
.type kpd_inject, @function
kpd_inject:
    adrp x9, g_kpd_mock_mask
    add x9, x9, :lo12:g_kpd_mock_mask
    str w0, [x9]
    ret

// kpd_poll() -> x0 = KPD_EVT_* (debounced, distinguishes short vs one-shot long press)
.global kpd_poll
.type kpd_poll, @function
kpd_poll:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    bl kpd_read_raw
    mov w19, w0                      // w19 = raw mask
    bl timer_uptime_ms
    mov x20, x0                      // x20 = now_ms

    adrp x21, g_kpd_raw_prev
    add x21, x21, :lo12:g_kpd_raw_prev
    ldr w9, [x21]
    cmp w19, w9
    b.eq 1f
    str w19, [x21]
    adrp x10, g_kpd_change_ms
    add x10, x10, :lo12:g_kpd_change_ms
    str x20, [x10]
    mov x0, #KPD_EVT_NONE
    b poll_done

1:
    // Require raw state to hold steady for KPD_DEBOUNCE_MS
    adrp x10, g_kpd_change_ms
    add x10, x10, :lo12:g_kpd_change_ms
    ldr x11, [x10]
    sub x11, x20, x11
    cmp x11, #KPD_DEBOUNCE_MS
    b.lo poll_none

    adrp x22, g_kpd_deb_mask
    add x22, x22, :lo12:g_kpd_deb_mask
    ldr w12, [x22]                   // previous stable mask

    cmp w19, w12
    b.ne state_edge

    // Steady hold: check one-shot long press (>= KPD_LONG_MS)
    cbz w19, poll_none
    adrp x9, g_kpd_long_sent
    add x9, x9, :lo12:g_kpd_long_sent
    ldr w10, [x9]
    cbnz w10, poll_none
    adrp x11, g_kpd_press_ms
    add x11, x11, :lo12:g_kpd_press_ms
    ldr x12, [x11]
    sub x12, x20, x12
    cmp x12, #KPD_LONG_MS
    b.lo poll_none
    mov w10, #1
    str w10, [x9]
    mov x0, #KPD_EVT_LONG
    b bump_evt

state_edge:
    str w19, [x22]
    cbz w19, released_edge
    // New press edge: latch start timestamp & reset long_sent
    adrp x9, g_kpd_press_ms
    add x9, x9, :lo12:g_kpd_press_ms
    str x20, [x9]
    adrp x9, g_kpd_long_sent
    add x9, x9, :lo12:g_kpd_long_sent
    str wzr, [x9]
    b poll_none

released_edge:
    // If long press already fired, suppress release short event
    adrp x9, g_kpd_long_sent
    add x9, x9, :lo12:g_kpd_long_sent
    ldr w10, [x9]
    cbnz w10, poll_none
    // Map released bit w12 -> NEXT(bit0), PREV(bit1), SELECT(other/multi)
    cmp w12, #1
    mov x0, #KPD_EVT_NEXT
    b.eq bump_evt
    cmp w12, #2
    mov x0, #KPD_EVT_PREV
    b.eq bump_evt
    mov x0, #KPD_EVT_SELECT

bump_evt:
    adrp x9, g_kpd_evt_count
    add x9, x9, :lo12:g_kpd_evt_count
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    b poll_done

poll_none:
    mov x0, #KPD_EVT_NONE
poll_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// kpd_dispatch_event(x0 = event) — apply key event cleanly to Slab-Metro UI
.global kpd_dispatch_event
.type kpd_dispatch_event, @function
kpd_dispatch_event:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // HOME/START (screen 5, #138) keypad path: NEXT/PREV cycle the HOME
    // tile focus (g_home_focus 0..13), SELECT taps the focused tile,
    // LONG goes to Diagnostics. Screens 0..4 keep the path below intact.
    adrp x9, g_ui_screen
    add x9, x9, :lo12:g_ui_screen
    ldr w10, [x9]
    cmp w10, #6
    b.eq lumen_evt
    cmp w10, #5
    b.ne evt_std
    cmp x0, #KPD_EVT_NEXT
    b.eq home_next
    cmp x0, #KPD_EVT_PREV
    b.eq home_prev
    cmp x0, #KPD_EVT_SELECT
    b.eq home_sel
    cmp x0, #KPD_EVT_LONG
    b.eq home_long
    b evt_done

home_next:
    adrp x9, g_home_focus
    add x9, x9, :lo12:g_home_focus
    ldr w0, [x9]
    add w0, w0, #1
    cmp w0, #14
    b.lo home_n_store
    mov w0, #0
home_n_store:
    str w0, [x9]
    bl home_focus_show
    mov x0, #KPD_EVT_NEXT
    b evt_done

home_prev:
    adrp x9, g_home_focus
    add x9, x9, :lo12:g_home_focus
    ldr w0, [x9]
    cbz w0, home_p_wrap
    sub w0, w0, #1
    b home_n_store
home_p_wrap:
    mov w0, #13
    b home_n_store

home_focus_show:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x9, g_home_focus_set
    add x9, x9, :lo12:g_home_focus_set
    mov w10, #1
    str w10, [x9]
    bl fb_ui_render
    ldp x29, x30, [sp], #16
    ret

home_sel:
    adrp x9, g_home_focus
    add x9, x9, :lo12:g_home_focus
    ldr w10, [x9]
    adr x11, ui_home_boxes
    lsl x10, x10, #4
    add x11, x11, x10
    ldr w0, [x11, #0]
    ldr w12, [x11, #8]
    add w0, w0, w12, lsr #1          // tile centre x
    ldr w1, [x11, #4]
    ldr w12, [x11, #12]
    add w1, w1, w12, lsr #1          // tile centre y
    bl ui_tap
    mov x0, #KPD_EVT_SELECT
    b evt_done

home_long:
    mov w0, #0                       // LONG on HOME -> Diagnostics (#138)
    bl ui_set_screen
    mov x0, #KPD_EVT_LONG
    b evt_done

// Lumen HOME (screen 6, Phase 3): NEXT/PREV cycle tile focus 0..15,
// SELECT taps the focused tile, LONG goes to Diagnostics.
lumen_evt:
    cmp x0, #KPD_EVT_NEXT
    b.eq lumen_next
    cmp x0, #KPD_EVT_PREV
    b.eq lumen_prev
    cmp x0, #KPD_EVT_SELECT
    b.eq lumen_sel
    cmp x0, #KPD_EVT_LONG
    b.eq lumen_long
    b evt_done
lumen_next:
    adrp x9, g_lumen_focus
    add x9, x9, :lo12:g_lumen_focus
    ldr w0, [x9]
    add w0, w0, #1
    cmp w0, #16
    b.lo lumen_n_store
    mov w0, #0
lumen_n_store:
    str w0, [x9]
    adrp x9, g_lumen_focus_set
    add x9, x9, :lo12:g_lumen_focus_set
    mov w10, #1
    str w10, [x9]
    bl fb_ui_render
    mov x0, #KPD_EVT_NEXT
    b evt_done
lumen_prev:
    adrp x9, g_lumen_focus
    add x9, x9, :lo12:g_lumen_focus
    ldr w0, [x9]
    cbz w0, lumen_p_wrap
    sub w0, w0, #1
    b lumen_n_store
lumen_p_wrap:
    mov w0, #15
    b lumen_n_store
lumen_sel:
    adrp x9, g_lumen_focus
    add x9, x9, :lo12:g_lumen_focus
    ldr w0, [x9]
    bl home_tile_box
    mov x9, x2
    lsr x9, x9, #1
    add x0, x0, x9
    mov x9, x3
    lsr x9, x9, #1
    add x1, x1, x9
    bl ui_tap
    mov x0, #KPD_EVT_SELECT
    b evt_done
lumen_long:
    mov w0, #0
    bl ui_set_screen
    mov x0, #KPD_EVT_LONG
    b evt_done

evt_std:
    cmp x0, #KPD_EVT_NEXT
    b.eq evt_next
    cmp x0, #KPD_EVT_PREV
    b.eq evt_prev
    cmp x0, #KPD_EVT_SELECT
    b.eq evt_sel
    cmp x0, #KPD_EVT_LONG
    b.eq evt_long
    b evt_done

evt_next:
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    ldr w0, [x9]                     // 0 -> becomes focus 0, 1..6 wraps 0..5
    cmp w0, #6
    b.lo 1f
    mov w0, #0
1:
    bl ui_set_focus
    mov x0, #KPD_EVT_NEXT
    b evt_done

evt_prev:
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    ldr w0, [x9]
    cmp w0, #1
    b.hi 2f
    mov w0, #5
    b 3f
2:
    sub w0, w0, #2
3:
    bl ui_set_focus
    mov x0, #KPD_EVT_PREV
    b evt_done

evt_sel:
    // Activate focused tile/bar via ui_tap center coordinates
    adrp x9, g_ui_focus_p1
    add x9, x9, :lo12:g_ui_focus_p1
    ldr w9, [x9]
    cmp w9, #2
    b.lo sel_harness
    cmp w9, #2
    b.eq sel_left
    cmp w9, #6
    b.eq sel_tab
    mov x0, #900
    mov x1, #500
    b sel_tap
sel_harness:
    mov x0, #300
    mov x1, #300
    b sel_tap
sel_left:
    mov x0, #200
    mov x1, #500
    b sel_tap
sel_tab:
    mov x0, #300
    mov x1, #2300
sel_tap:
    bl ui_tap
    mov x0, #KPD_EVT_SELECT
    b evt_done

evt_long:
    // Toggle Home (0) <-> Full-Screen Console (3)
    adrp x9, g_ui_screen
    add x9, x9, :lo12:g_ui_screen
    ldr w0, [x9]
    cmp w0, #3
    mov w1, #3
    csel w0, wzr, w1, eq
    bl ui_set_screen
    mov x0, #KPD_EVT_LONG

evt_done:
    ldp x29, x30, [sp], #16
    ret

// kpd_status() — print keypad state & event count over UART
.global kpd_status
.type kpd_status, @function
kpd_status:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adr x0, msg_kpd_raw
    bl uart_puts
    bl kpd_read_raw
    bl uart_puthex
    adr x0, msg_kpd_evts
    bl uart_puts
    adrp x9, g_kpd_evt_count
    add x9, x9, :lo12:g_kpd_evt_count
    ldr x0, [x9]
    bl uart_putdec
    adr x0, msg_kpd_crlf
    bl uart_puts

    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_kpd_raw:  .asciz "kpd: raw=0x"
msg_kpd_evts: .asciz " events="
msg_kpd_crlf: .asciz "\r\n"
