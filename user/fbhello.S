// user/fbhello.S — EL0 framebuffer example for #56 (toolkit EL0 path).
//
// A standalone flat EL0 app (linked at the fixed user window via
// user/flat.ld + libaina) that draws a āinaUI-style composition
// directly into the framebuffer mapped by SYS_FB_INFO, flushes with
// SYS_FB_FLUSH, then reads pixels back and self-verifies. This is the
// EL0 counterpart of the kernel-side DEMO screen (screen 4): EL0 apps
// draw by writing the mapped FB themselves, using the fbinfo geometry
// (va/width/height/stride) returned by aina_fb_info().
//
// Build: make fbhello  (build/fbhello.aina). Run it as an init service
// (see tests/unit/test_fbhello.sh) or via the flat loader.
// Prints "FBHELLO: PASS" and exits 0 on success, "FBHELLO: FAIL" + 1
// otherwise.

#ifdef FLAT_USER_BUILD

.section .text
.align 4
.global _start
_start:
    // fb_info into the static out buffer.
    adrp x0, fbinfo_buf
    add x0, x0, :lo12:fbinfo_buf
    bl aina_fb_info
    cbnz x0, fb_fail
    adrp x9, fbinfo_buf
    add x9, x9, :lo12:fbinfo_buf
    ldr x10, [x9]                    // user VA of mapped FB
    adrp x11, fb_va
    add x11, x11, :lo12:fb_va
    str x10, [x11]
    cbz x10, fb_fail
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
    b.lo fb_fail
    cmp w11, #600
    b.lo fb_fail

    // Background: full ink canvas.
    movz w4, #0x1414
    movk w4, #0xFF14, lsl #16        // COL_INK 0xFF141414
    mov x0, #0
    mov x1, #0
    adrp x13, fb_w
    add x13, x13, :lo12:fb_w
    ldr w2, [x13]
    adrp x13, fb_h
    add x13, x13, :lo12:fb_h
    ldr w3, [x13]
    bl fb_rect

    // Orange border (24 px, inset 40).
    adrp x13, fb_w
    add x13, x13, :lo12:fb_w
    ldr w19, [x13]                   // w
    adrp x13, fb_h
    add x13, x13, :lo12:fb_h
    ldr w20, [x13]                   // h
    movz w23, #0x6AFF
    movk w23, #0xFF2B, lsl #16       // COL_ORANGE
    // top
    mov x0, #40
    mov x1, #40
    sub w2, w19, #80
    mov w3, #24
    mov w4, w23
    bl fb_rect
    // bottom
    mov x0, #40
    sub x1, x20, #64
    sub w2, w19, #80
    mov w3, #24
    mov w4, w23
    bl fb_rect
    // left
    mov x0, #40
    mov x1, #40
    mov w2, #24
    sub w3, w20, #80
    mov w4, w23
    bl fb_rect
    // right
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

    // Checker strip inside the bottom border: 32px squares, alternate
    // orange/ink, y = h-160, height 64.
    mov x21, #64                     // x cursor
    sub x22, x20, #160               // y
    mov w23, #0
fb_chk_loop:
    add x9, x21, #32
    cmp x9, x19
    b.hs fb_chk_done
    cmp w23, #0
    b.ne fb_chk_ink
    movz w24, #0x6AFF
    movk w24, #0xFF2B, lsl #16
    b fb_chk_col
fb_chk_ink:
    movz w24, #0x1414
    movk w24, #0xFF14, lsl #16
fb_chk_col:
    mov x0, x21
    mov x1, x22
    mov w2, #32
    mov w3, #64
    mov w4, w24
    bl fb_rect
    add x21, x21, #32
    eor w23, w23, #1
    b fb_chk_loop
fb_chk_done:

    bl aina_fb_flush
    cbnz x0, fb_fail

    // Read back: border (45,45)=orange, accent (w/2,210)=lime,
    // panel (w/2,400)=card, background (10,10)=ink.
    mov x0, #45
    mov x1, #45
    bl fb_pixel
    movz w9, #0x6AFF
    movk w9, #0xFF2B, lsl #16
    cmp w0, w9
    b.ne fb_fail
    lsr x0, x19, #1
    mov x1, #210
    bl fb_pixel
    movz w9, #0xFFDF
    movk w9, #0xFF5E, lsl #16
    cmp w0, w9
    b.ne fb_fail
    lsr x0, x19, #1
    mov x1, #400
    bl fb_pixel
    movz w9, #0x1E1E
    movk w9, #0xFF1E, lsl #16
    cmp w0, w9
    b.ne fb_fail
    mov x0, #10
    mov x1, #10
    bl fb_pixel
    movz w9, #0x1414
    movk w9, #0xFF14, lsl #16
    cmp w0, w9
    b.ne fb_fail

    mov x0, #1
    adr x1, msg_pass
    mov x2, #(msg_pass_end - msg_pass)
    bl aina_write
    mov x0, #0
    bl aina_exit
fb_fail:
    mov x0, #1
    adr x1, msg_fail
    mov x2, #(msg_fail_end - msg_fail)
    bl aina_write
    mov x0, #1
    bl aina_exit
1:
    b 1b

// fb_rect(x0=x, x1=y, x2=w, x3=h, w4=color) — clipped by caller bounds.
// Preserves x19-x28.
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
    ldr x25, [x9]                    // stride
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
msg_pass:
    .ascii "FBHELLO: PASS\r\n"
msg_pass_end:
msg_fail:
    .ascii "FBHELLO: FAIL\r\n"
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

#endif
