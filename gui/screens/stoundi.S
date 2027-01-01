// gui/screens/stoundi.S — Thin modular Stoundi chat screen for āinaUI (screen 12).
// Registered cleanly with gui/core/screen_mgr.S (strict blr dispatch).
// Composes gui/widgets/keyboard.S + gui/client/stoundi_client.S — zero hal/kernel calls.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/theme.inc"

.equ STOUNDI_SCREEN_ID,  12
.equ STOUNDI_MAX_PROMPT, 40
.equ STOUNDI_HIT_HOME,   203
.equ STOUNDI_HIT_ASK,    202
.equ STOUNDI_HIT_CLEAR,  201
.equ STOUNDI_HIT_DEL,    200
.equ STOUNDI_HIT_SPACE,  32

// COL_* tokens from theme.inc: 0xAABBGGRR RGBA8888 little-endian
// COL_CARD = 0xFF1E1E1E, COL_INK = 0xFF141414, COL_PAPER = 0xFFE8F0F3, COL_ORANGE = 0xFF2B6AFF

.section .rodata
.align 4
.global st_ui_prompt_text
st_ui_prompt_text:
    .asciz "Stoundi"

.global st_ui_btn_clear
st_ui_btn_clear:
    .asciz "Clear"

.global st_ui_btn_ask
st_ui_btn_ask:
    .asciz "Ask"

.global st_ui_btn_home
st_ui_btn_home:
    .asciz "Home"

.section .bss
.balign 8
g_st_ui_state:   .zero 4             // 0=idle, 1=thinking, 2=reply, 3=error
g_st_ui_len:     .zero 4
g_st_ui_seq:     .zero 4
.balign 8
g_st_ui_prompt:  .zero 64
g_st_ui_reply:   .zero 96

.section .data
.balign 8
.global g_stoundi_screen_desc
.type g_stoundi_screen_desc, @object
g_stoundi_screen_desc:
    .word STOUNDI_SCREEN_ID
    .word 0                          // flags
    .quad stoundi_on_enter
    .quad stoundi_on_render
    .quad stoundi_on_tap
    .quad 0                          // on_key
    .quad stoundi_on_tick
.size g_stoundi_screen_desc, 48

.section .text

FUNC_BEGIN stoundi_on_enter
    ADR_ABS x9, g_st_ui_state
    str wzr, [x9]
    ADR_ABS x9, g_st_ui_len
    str wzr, [x9]
    ADR_ABS x9, g_st_ui_seq
    str wzr, [x9]
    ADR_ABS x9, g_st_ui_prompt
    strb wzr, [x9]
    ADR_ABS x9, g_st_ui_reply
    strb wzr, [x9]
    ret
FUNC_END stoundi_on_enter

// Render the Stoundi UI: prompt header, reply text area, and input controls
FUNC_BEGIN stoundi_on_render
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    // Init fb base / geometry
    mov x0, #0
    bl gui_fb_init                   // x0=front, w1=width, w2=height, w3=stride
    mov x25, x0                      // x25 = frontbuffer base
    mov x19, x1                      // width
    mov x20, x2                      // height

    // Clear screen with card background (0xFF1E1E1E)
    movz w1, #0x1E1E
    movk w1, #0xFF, lsl #16
    bl gui_fb_clear

    // Render prompt header band (y=0..84)
    mov x0, #0
    mov x1, #82
    adrp x2, g_ui_fb_width
    add x2, x2, :lo12:g_ui_fb_width
    ldr w2, [x2]                     // full width
    mov x3, #3
    // COL_CARD = 0xFF1E1E1E
    movz w4, #0x1E1E
    movk w4, #0xFF, lsl #16
    bl gui_fb_draw_rect

    // Stoundi title text
    mov x0, #34
    mov x1, #28
    adr x2, st_ui_prompt_text        // label: "Stoundi"
    // COL_INK = 0xFF141414
    movz w3, #0x1414
    movk w3, #0x14, lsl #16
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    // Render reply text area below header
    // Check if reply is ready by polling the daemon
    ADR_ABS x9, g_st_ui_state
    ldr w10, [x9]
    cmp w10, #2                      // reply ready?
    b.ne 1f                           // no, skip reply rendering

    // Render reply rect
    mov x0, #34
    mov x1, #112
    mov x2, #640                      // width for clipping context
    mov x3, #64                       // height
    // COL_PAPER = 0xFFE8F0F3
    movz w4, #0xE8F0
    movk w4, #0xFF, lsl #16
    mov w5, #2
    bl gui_fb_draw_rect

    // Render reply buffer line by line (up to 3 lines)
    ADR_ABS x9, g_st_ui_reply
    mov x26, #96                       // reply buffer size
    mov x27, #0                        // line counter
    mov x10, #640                      // screen width
    mov x11, #48                       // start y (after header + some margin)

2:
    // Extract one line (up to 16 chars from reply buffer)
    cbz x27, 3f                         // done if at end
    mov x12, #16                        // max chars per line
    mul x12, x27, x12                  // offset into reply buffer
    ADR_ABS x13, g_st_ui_reply
    add x13, x13, x12
    ldrb w12, [x13]                    // first byte
    cbz w12, 3f                         // null terminator, skip

    // Render the line
    mov x0, #34
    mov x1, #120
    // render line at y = 48 + line*24
    add x11, x11, #24
    // COL_INK for text
    movz w3, #0x1414
    movk w3, #0x14, lsl #16
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    add x27, x27, #1
    b 2b

3:
    // Input control bar at bottom
    mov x0, #34
    mov x1, #200
    mov x2, #640
    mov x3, #48
    // COL_CARD again
    movz w4, #0x1E1E
    movk w4, #0xFF, lsl #16
    bl gui_fb_draw_rect

    // Clear/Submit/Space buttons (simplified: just render labels)
    mov x0, #34
    mov x1, #216
    adr x2, st_ui_btn_clear          // label
    // COL_INK
    movz w3, #0x1414
    movk w3, #0x14, lsl #16
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    mov x0, #34
    mov x1, #248
    adr x2, st_ui_btn_ask            // label
    movz w3, #0x1414
    movk w3, #0x14, lsl #16
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    // Home button back
    mov x0, #34
    mov x1, #272
    adr x2, st_ui_btn_home           // label
    movz w3, #0x1414
    movk w3, #0x14, lsl #16
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text

    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END stoundi_on_render

// stoundi_on_tap(w0 = tap_x, w1 = tap_y) -> w0 = hit_id
FUNC_BEGIN stoundi_on_tap
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0
    mov w20, w1

    // Header HOME button: x=24..224, y=24..144
    mov w2, #24
    mov w3, #24
    mov w4, #200
    mov w5, #120
    bl lib_rect_contains
    cbnz w0, st_home

    // Delegate keyboard hit-testing to reusable widget
    mov w0, w19
    mov w1, w20
    mov w2, #0                       // default QWERTY layout
    bl ainaui_kb_hit_test
    cbz w0, st_ret

    mov w19, w0                      // hit_id
    cmp w19, #STOUNDI_HIT_DEL
    b.eq st_del
    cmp w19, #STOUNDI_HIT_CLEAR
    b.eq st_clear
    cmp w19, #STOUNDI_HIT_ASK
    b.eq st_ask
    // Printable ASCII character (SPACE or 'a'..'z')
    ADR_ABS x9, g_st_ui_len
    ldr w10, [x9]
    cmp w10, #STOUNDI_MAX_PROMPT
    b.hs st_done_hit
    ADR_ABS x11, g_st_ui_prompt
    strb w19, [x11, x10]
    add w10, w10, #1
    strb wzr, [x11, x10]
    str w10, [x9]
    ADR_ABS x9, g_st_ui_state
    str wzr, [x9]
    b st_done_hit

st_del:
    ADR_ABS x9, g_st_ui_len
    ldr w10, [x9]
    cbz w10, st_done_hit
    sub w10, w10, #1
    str w10, [x9]
    ADR_ABS x11, g_st_ui_prompt
    strb wzr, [x11, x10]
    b st_done_hit

st_clear:
    bl stoundi_on_enter
    b st_done_hit

st_ask:
    ADR_ABS x9, g_st_ui_len
    ldr w10, [x9]
    cbz w10, st_done_hit
    ADR_ABS x0, g_st_ui_prompt
    bl stoundi_client_submit
    cmp w0, #0
    b.lt st_err
    ADR_ABS x9, g_st_ui_seq
    str w0, [x9]
    ADR_ABS x9, g_st_ui_state
    mov w10, #1                      // thinking
    str w10, [x9]
    b st_done_hit

st_err:
    ADR_ABS x9, g_st_ui_state
    mov w10, #3                      // error
    str w10, [x9]
    b st_done_hit

st_home:
    mov w0, #6                       // āinaUI HOME screen id
    bl ainaui_screen_set
    mov w0, #STOUNDI_HIT_HOME
    b st_ret

st_done_hit:
    mov w0, w19
st_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END stoundi_on_tap

FUNC_BEGIN stoundi_on_tick
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADR_ABS x9, g_st_ui_state
    ldr w10, [x9]
    cmp w10, #1                      // thinking?
    b.ne 1f
    ADR_ABS x9, g_st_ui_seq
    ldr w0, [x9]
    ADR_ABS x1, g_st_ui_reply
    mov x2, #96
    bl stoundi_client_poll
    cmp w0, #1
    b.ne 1f
    ADR_ABS x9, g_st_ui_state
    mov w10, #2                      // reply ready
    str w10, [x9]
1:
    ldp x29, x30, [sp], #16
    ret
FUNC_END stoundi_on_tick

// Getters for tests & renderers
FUNC_BEGIN stoundi_ui_get_state
    ADR_ABS x9, g_st_ui_state
    ldr w0, [x9]
    ret
FUNC_END stoundi_ui_get_state

FUNC_BEGIN stoundi_ui_get_prompt
    ADR_ABS x0, g_st_ui_prompt
    ret
FUNC_END stoundi_ui_get_prompt

FUNC_BEGIN stoundi_ui_get_reply
    ADR_ABS x0, g_st_ui_reply
    ret
FUNC_END stoundi_ui_get_reply
