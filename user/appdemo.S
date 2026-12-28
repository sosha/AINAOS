// user/appdemo.S — windowed EL0 demo app for #56 (launcher/compositor proof).
//
// A standalone flat EL0 app (linked at the fixed user window via
// user/flat.ld + libaina), launched by touch from the HOME "AppDemo"
// tile through the APP.DEMO capability (kernel/win.S). It draws a
// āinaUI-style composition into its mapped window surface
// (SYS_FB_INFO returns the window geometry when launched windowed),
// composites with SYS_FB_FLUSH, then loops on SYS_TOUCH_READ: every
// tap inside the window cycles the accent square color and grows the
// tap bar. The kernel closes it on an outside tap or keypad LONG.
//
// Build: make appdemo  (build/appdemo.aina). The kshell/QEMU kernel
// images embed it via user/appdemo_blob.S and exec it windowed.

#ifdef FLAT_USER_BUILD

.section .text
.align 4
.global _start
_start:
    mov x0, #1
    adr x1, msg_start
    mov x2, #(msg_start_end - msg_start)
    bl aina_write
    // fb_info into the static out buffer (window VA + geometry).
    adrp x0, fbinfo_buf
    add x0, x0, :lo12:fbinfo_buf
    bl aina_fb_info
    cbnz x0, app_fail
    adrp x9, fbinfo_buf
    add x9, x9, :lo12:fbinfo_buf
    ldr x10, [x9]                    // mapped VA (window surface)
    adrp x11, fb_va
    add x11, x11, :lo12:fb_va
    str x10, [x11]
    cbz x10, app_fail
    ldr w10, [x9, #8]                // width
    ldr w11, [x9, #12]               // height
    ldr w12, [x9, #16]               // stride (bytes)
    adrp x13, fb_w
    add x13, x13, :lo12:fb_w
    str w10, [x13]
    adrp x13, fb_h
    add x13, x13, :lo12:fb_h
    str w11, [x13]
    adrp x13, fb_stride
    add x13, x13, :lo12:fb_stride
    str w12, [x13]
    cmp w10, #800
    b.lo app_fail
    cmp w11, #600
    b.lo app_fail

    bl app_draw                      // initial composition (accent idx 0)
    bl aina_fb_flush
    cbnz x0, app_fail

    // Self-verify: accent square center is orange (panel surface readback).
    adrp x9, fb_w
    add x9, x9, :lo12:fb_w
    ldr w19, [x9]                    // w (w-load: fb_h follows in bss!)
    lsr x0, x19, #1
    mov x1, #840                     // square y=600 h=480 -> center 840
    bl fb_pixel
    movz w9, #0x6AFF
    movk w9, #0xFF2B, lsl #16        // COL_ORANGE 0xFF2B6AFF
    cmp w0, w9
    b.ne app_fail

    mov x0, #1
    adr x1, msg_ready
    mov x2, #(msg_ready_end - msg_ready)
    bl aina_write

app_loop:
    adrp x0, ev_buf
    add x0, x0, :lo12:ev_buf
    mov x1, #0                       // blocking: kernel yields until an event
    bl aina_touch_read
    cbz x0, app_event
    b app_loop                       // transient error: retry (never sleeps)

app_event:
    adrp x9, ev_buf
    add x9, x9, :lo12:ev_buf
    ldr w10, [x9]                    // type
    cmp w10, #1
    b.eq app_tap_down
    // up (or unknown): acknowledge on the console, keep looping.
    mov x0, #1
    adr x1, msg_up
    mov x2, #(msg_up_end - msg_up)
    bl aina_write
    b app_loop

app_tap_down:
    adrp x9, tap_count
    add x9, x9, :lo12:tap_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    adrp x9, color_idx
    add x9, x9, :lo12:color_idx
    ldr w10, [x9]
    add w10, w10, #1
    and w10, w10, #3
    str w10, [x9]
    bl app_draw                      // redraw accent + tap bar
    bl aina_fb_flush
    mov x0, #1
    adr x1, msg_tap
    mov x2, #(msg_tap_end - msg_tap)
    bl aina_write
    b app_loop

app_fail:
    mov x0, #1
    adr x1, msg_fail
    mov x2, #(msg_fail_end - msg_fail)
    bl aina_write
    mov x0, #1
    bl aina_exit
1:
    b 1b

// app_draw() — full window composition; accent color from color_idx,
// tap bar width from tap_count. Clobbers caller-saved; fb_rect keeps x19+.
app_draw:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adrp x9, fb_w
    add x9, x9, :lo12:fb_w
    ldr w19, [x9]                    // w (w-loads: 4-byte globals are adjacent)
    adrp x9, fb_h
    add x9, x9, :lo12:fb_h
    ldr w20, [x9]                    // h

    // Background: full ink canvas.
    movz w4, #0x1414
    movk w4, #0xFF14, lsl #16        // COL_INK 0xFF141414
    mov x0, #0
    mov x1, #0
    mov x2, x19
    mov x3, x20
    bl fb_rect

    // Orange border (24 px, inset 40).
    movz w23, #0x6AFF
    movk w23, #0xFF2B, lsl #16       // COL_ORANGE
    mov x0, #40
    mov x1, #40
    sub w2, w19, #80
    mov w3, #24
    mov w4, w23
    bl fb_rect
    mov x0, #40
    sub x1, x20, #64
    sub w2, w19, #80
    mov w3, #24
    mov w4, w23
    bl fb_rect
    mov x0, #40
    mov x1, #40
    mov w2, #24
    sub w3, w20, #80
    mov w4, w23
    bl fb_rect
    sub x0, x19, #64
    mov x1, #40
    mov w2, #24
    sub w3, w20, #80
    mov w4, w23
    bl fb_rect

    // Panel card + lime accent bar.
    movz w23, #0x1E1E
    movk w23, #0xFF1E, lsl #16       // COL_CARD
    mov x0, #100
    mov x1, #200
    sub w2, w19, #200
    mov w3, #400
    mov w4, w23
    bl fb_rect
    movz w23, #0xFFDF
    movk w23, #0xFF5E, lsl #16       // COL_LIME 0xFF5EFFDF
    mov x0, #100
    mov x1, #200
    sub w2, w19, #200
    mov w3, #24
    mov w4, w23
    bl fb_rect

    // Accent square 480x480 centered at ((w-480)/2, 600), cycling color.
    adrp x9, color_idx
    add x9, x9, :lo12:color_idx
    ldr w10, [x9]
    adr x11, accent_colors
    ldr w23, [x11, x10, lsl #2]
    sub x0, x19, #480
    lsr x0, x0, #1
    mov x1, #600
    mov w2, #480
    mov w3, #480
    mov w4, w23
    bl fb_rect

    // Tap bar: track (card) + filled portion (lime), 48 px per tap.
    mov x0, #64
    sub x1, x20, #160
    sub w2, w19, #128
    mov w3, #64
    movz w4, #0x1E1E
    movk w4, #0xFF1E, lsl #16        // COL_CARD
    bl fb_rect
    adrp x9, tap_count
    add x9, x9, :lo12:tap_count
    ldr w10, [x9]
    mov w11, #48
    mul w10, w10, w11                // filled width
    sub w11, w19, #128
    cmp w10, w11
    b.ls 1f
    mov w10, w11
1:
    cbz w10, app_draw_done
    mov x0, #64
    sub x1, x20, #160
    mov w2, w10
    mov w3, #64
    movz w4, #0xFFDF
    movk w4, #0xFF5E, lsl #16        // COL_LIME
    bl fb_rect
app_draw_done:
    ldp x29, x30, [sp], #16
    ret

// fb_rect(x0=x, x1=y, x2=w, x3=h, w4=color) — clipped by caller bounds.
// Preserves x19-x28. (Same helper as user/fbhello.S.)
fb_rect:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, xzr, [sp, #-16]!
    mov x19, x0                      // x
    mov x20, x1                      // y
    mov x21, x2                      // w
    mov x22, x3                      // h
    mov w23, w4                      // color
    adrp x9, fb_stride
    add x9, x9, :lo12:fb_stride
    ldr w25, [x9]                    // stride (w-load: adjacent bss follows)
    adrp x9, fb_va
    add x9, x9, :lo12:fb_va
    ldr x9, [x9]                     // va base
    mul x24, x20, x25
    add x24, x24, x19, lsl #2
    add x24, x24, x9                 // row ptr
    mov x11, #0
fb_row_loop:
    cmp x11, x22
    b.hs fb_rect_done
    mov x12, #0
fb_col_loop:
    cmp x12, x21
    b.hs fb_next_row
    str w23, [x24, x12, lsl #2]
    add x12, x12, #1
    b fb_col_loop
fb_next_row:
    add x24, x24, x25
    add x11, x11, #1
    b fb_row_loop
fb_rect_done:
    ldp x25, xzr, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fb_pixel(x0=x, x1=y) -> w0 = pixel word at (x,y) in mapped FB.
fb_pixel:
    adrp x9, fb_stride
    add x9, x9, :lo12:fb_stride
    ldr x9, [x9]
    mul x9, x1, x9
    adrp x10, fb_va
    add x10, x10, :lo12:fb_va
    ldr x10, [x10]
    add x9, x9, x0, lsl #2
    ldr w0, [x10, x9]
    ret

.section .rodata
accent_colors:
    .word 0xFF2B6AFF                 // orange
    .word 0xFF5EFFDF                 // lime
    .word 0xFF7FD4FF                 // sky
    .word 0xFFC8B8FF                 // lilac
msg_start:
    .ascii "APPDEMO: start\r\n"
msg_start_end:
msg_ready:
    .ascii "APPDEMO: ready\r\n"
msg_ready_end:
msg_tap:
    .ascii "APPDEMO: tap\r\n"
msg_tap_end:
msg_up:
    .ascii "APPDEMO: up\r\n"
msg_up_end:
msg_fail:
    .ascii "APPDEMO: FAIL\r\n"
msg_fail_end:

.section .bss
.align 8
fbinfo_buf:
    .skip 32
fb_va:
    .skip 8
fb_w:
    .skip 4
fb_h:
    .skip 4
fb_stride:
    .skip 4
ev_buf:
    .skip 16                         // {type, x, y, seq}
tap_count:
    .skip 4
color_idx:
    .skip 4

#endif
