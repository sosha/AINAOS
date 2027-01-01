// gui/logic/llm_app.S - Pre-installed Stoundi app (screen 12).
//
// Minimal phone-sized chat UI launched from the āinaUI HOME "Stoundi" tile:
//   - prompt card (typed question)
//   - reply card (daemon SHM_REPLY, copied into local BSS on submit)
//   - on-screen QWERTY keyboard + SPACE / CLEAR / DEL / ASK
//   - HOME button in the header returns to āinaUI HOME (screen 6)
//
// The keyboard edits g_llm_prompt in place; ASK calls the existing kernel
// helper llm_host_query() which sends the prompt over SHM + IPC to the
// resident EL0 LLM daemon, waits for SHM_ACK_SEQ, runs the capability action
// and refreshes the framebuffer.  The displayed reply is the daemon's
// structured completion from the real int8 transformer forward pass.

.equ S_LLM_SCREEN,  12
.equ LLM_MAX_PROMPT, 40

// 32-bit RGBA8888 (0xAABBGGRR) tokens, matching the HOME palette.
.equ C_BG,        0xFF141414
.equ C_CARD,      0xFF1E1E1E
.equ C_PAPER,     0xFFE8F0F3
.equ C_MUTED,     0xFFC9C5BC
.equ C_INK,       0xFF141414
.equ C_BLUE,      0xFFD47800
.equ C_BLUE_DEEP, 0xFF9E5A00
.equ C_SLATE,     0xFF7B6B5B
.equ C_ORANGE,    0xFF2B6AFF

// Keyboard layout geometry (real pixels, 1440x2560 panel).
.equ KB_Y0,       1300
.equ KB_KEY_W,    128
.equ KB_KEY_H,    220
.equ KB_PITCH_X,  140
.equ KB_PITCH_Y,  240

.macro LOAD32 reg, imm
    movz \reg, #(\imm & 0xFFFF)
    movk \reg, #((\imm >> 16) & 0xFFFF), lsl #16
.endm

.section .bss
.balign 8
.global g_llm_state
g_llm_state:
    .zero 4                          // 0=idle, 1=thinking, 2=reply, 3=error
.global g_llm_len
g_llm_len:
    .zero 4                          // current prompt length (0..40)
.global g_llm_prompt
g_llm_prompt:
    .zero 64                         // typed question, NUL-terminated
.global g_llm_reply
g_llm_reply:
    .zero 96                         // copied from SHM_REPLY for display
.global g_llm_gen
g_llm_gen:
    .zero 64                         // copied from SHM_GEN (telemetry/tests)
.global g_llm_layout
g_llm_layout:
    .zero 4                          // 0=qwerty, 1=shift, 2=symbols, 3=numbers

.section .rodata
.balign 4
llm_txt_title:       .asciz "Stoundi"
llm_txt_home:        .asciz "HOME"
llm_txt_you:         .asciz "YOU"
llm_txt_aina:        .asciz "AINA"
llm_txt_placeholder: .asciz "TYPE A QUESTION BELOW"
llm_txt_ready:       .asciz "READY. ASK ME SOMETHING."
llm_txt_thinking:    .asciz "THINKING..."
llm_txt_error:       .asciz "ERROR: NO RESPONSE"
llm_txt_try:         .asciz "TRY: STATUS / CAM / WIFI / PHONE / FP"
llm_txt_space:       .asciz "SPACE"
llm_txt_clear:       .asciz "CLEAR"
llm_txt_ask:         .asciz "ASK"
llm_txt_shift:       .asciz "SHIFT"
llm_txt_layout_num:  .asciz "123"
llm_txt_layout_abc:  .asciz "ABC"
llm_txt_del:         .asciz "DEL"
llm_txt_foot_ready:  .asciz "LLM READY - TAP KEYS TO TYPE"
llm_txt_foot_busy:   .asciz "LLM WORKING..."
llm_txt_foot_ok:     .asciz "LLM REPLY SHOWN"
llm_txt_foot_err:    .asciz "LLM ERROR"
.balign 8
llm_kb_row_table:
    .quad kb_row0, kb_row1, kb_row2
    .quad kb_row0_shift, kb_row1_shift, kb_row2_shift
    .quad kb_row0_sym, kb_row1_sym, kb_row2_sym
    .quad kb_row0_num, kb_row1_num, kb_row2_num

.section .text
.align 4

// llm_app_reset() - clear prompt/reply state each time the app is opened.
.global llm_app_reset
.type llm_app_reset, @function
llm_app_reset:
    adrp x9, g_llm_state
    add x9, x9, :lo12:g_llm_state
    mov x10, #29                     // 29 x 8 = 232 bytes of BSS state
1:
    str xzr, [x9], #8
    subs x10, x10, #1
    b.ne 1b
    adrp x9, g_llm_layout
    add x9, x9, :lo12:g_llm_layout
    str wzr, [x9]
    ret

// llm_keyboard_row_ptr(w0=mode, w1=row) -> x0=key string.
.type llm_keyboard_row_ptr, @function
llm_keyboard_row_ptr:
    add w2, w0, w0, lsl #1
    add w2, w2, w1
    adrp x9, llm_kb_row_table
    add x9, x9, :lo12:llm_kb_row_table
    ldr x0, [x9, x2, lsl #3]
    ret

// llm_clear_reply() - prompt edits invalidate the previous reply card.
.type llm_clear_reply, @function
llm_clear_reply:
    adrp x9, g_llm_state
    add x9, x9, :lo12:g_llm_state
    str wzr, [x9]
    adrp x9, g_llm_reply
    add x9, x9, :lo12:g_llm_reply
    strb wzr, [x9]
    adrp x9, g_llm_gen
    add x9, x9, :lo12:g_llm_gen
    strb wzr, [x9]
    ret

// llm_copy_cstr(x0=src, x1=dst, x2=max) - bounded NUL-terminated copy.
.type llm_copy_cstr, @function
llm_copy_cstr:
    mov x9, #0
    sub x10, x2, #1
1:
    cmp x9, x10
    b.hs 2f
    ldrb w11, [x0, x9]
    strb w11, [x1, x9]
    cbz w11, 3f
    add x9, x9, #1
    b 1b
2:
    strb wzr, [x1, x9]
3:
    ret

// llm_draw_key(x0=x, x1=y, x2=w, x3=h, x4=fill, x5=text, x6=cstr, w7=size)
// Draws a rounded key and centres its label.
.type llm_draw_key, @function
llm_draw_key:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    mov x19, x0                      // x
    mov x20, x1                      // y
    mov x21, x2                      // w
    mov x22, x3                      // h
    mov x23, x4                      // fill
    mov x24, x5                      // text
    mov x25, x6                      // cstr
    mov x26, x7                      // size

    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, #16                      // corner radius
    mov w5, w23
    bl gui_fb_draw_rounded_rect

    mov x0, x25
    mov w1, w26
    bl fb_text_width_aa
    mov x27, x0                      // label width

    sub x9, x21, x27
    lsr x9, x9, #1
    add x0, x19, x9                  // centred x
    sub x9, x22, x26
    lsr x9, x9, #1
    add x1, x20, x9                  // centred y
    mov x2, x25
    mov w3, w24
    mov w4, w26
    bl gui_fb_draw_text_aa

    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// llm_draw_row(x0=start_x, x1=y, x2=letters, x3=count, x4=fill, x5=text,
//              x6=size) - draws a row of single-letter keys.
.type llm_draw_row, @function
llm_draw_row:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    sub sp, sp, #16                  // [sp] = 2-byte label buffer
    mov x19, x0                      // start x
    mov x20, x1                      // y
    mov x21, x2                      // letters
    mov x22, x3                      // count
    mov x23, x4                      // fill
    mov x24, x5                      // text
    mov x25, x6                      // size
    mov x26, #0                      // i
lrow_loop:
    cmp x26, x22
    b.hs lrow_done
    ldrb w9, [x21, x26]
    strb w9, [sp, #0]
    strb wzr, [sp, #1]
    mov x0, #KB_PITCH_X
    mul x0, x26, x0
    add x0, x0, x19
    mov x1, x20
    mov x2, #KB_KEY_W
    mov x3, #KB_KEY_H
    mov x4, x23
    mov x5, x24
    mov x6, sp
    mov w7, w25
    bl llm_draw_key
    add x26, x26, #1
    b lrow_loop
lrow_done:
    add sp, sp, #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// llm_app_render() - full LLM app frame into the active backbuffer.
.global llm_app_render
.type llm_app_render, @function
llm_app_render:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    LOAD32 w0, C_BG
    bl gui_fb_clear

    // ---- Header ---------------------------------------------------------
    mov x0, #0
    mov x1, #0
    mov x2, #1440
    mov x3, #176
    LOAD32 w4, C_CARD
    bl gui_fb_draw_rect
    mov x0, #0
    mov x1, #172
    mov x2, #1440
    mov x3, #4
    LOAD32 w4, C_BLUE
    bl gui_fb_draw_rect

    mov x0, #84
    mov x1, #54
    adr x2, llm_txt_title
    LOAD32 w3, C_PAPER
    mov w4, #64
    bl gui_fb_draw_text_aa

    mov x0, #1136
    mov x1, #40
    mov x2, #264
    mov x3, #96
    LOAD32 w4, C_BLUE_DEEP
    LOAD32 w5, C_PAPER
    adr x6, llm_txt_home
    mov w7, #44
    bl llm_draw_key

    // ---- Prompt card ----------------------------------------------------
    mov x0, #48
    mov x1, #208
    mov x2, #1344
    mov x3, #240
    mov x4, #16
    LOAD32 w5, C_CARD
    bl gui_fb_draw_rounded_rect
    mov x0, #48
    mov x1, #208
    mov x2, #1344
    mov x3, #240
    mov w4, #4
    LOAD32 w5, C_BLUE_DEEP
    bl gui_fb_draw_rect_outline

    mov x0, #80
    mov x1, #232
    adr x2, llm_txt_you
    LOAD32 w3, C_BLUE
    mov w4, #32
    bl gui_fb_draw_text_aa

    adrp x9, g_llm_len
    add x9, x9, :lo12:g_llm_len
    ldr w10, [x9]
    cbz w10, lr_prompt_empty
    mov x0, #80
    mov x1, #312
    adrp x2, g_llm_prompt
    add x2, x2, :lo12:g_llm_prompt
    LOAD32 w3, C_PAPER
    mov w4, #52
    bl gui_fb_draw_text_aa
    b lr_prompt_done
lr_prompt_empty:
    mov x0, #80
    mov x1, #316
    adr x2, llm_txt_placeholder
    LOAD32 w3, C_MUTED
    mov w4, #44
    bl gui_fb_draw_text_aa
lr_prompt_done:

    // ---- Reply card -----------------------------------------------------
    mov x0, #48
    mov x1, #480
    mov x2, #1344
    mov x3, #760
    mov x4, #16
    LOAD32 w5, C_CARD
    bl gui_fb_draw_rounded_rect
    mov x0, #48
    mov x1, #480
    mov x2, #1344
    mov x3, #760
    mov w4, #4
    LOAD32 w5, C_BLUE_DEEP
    bl gui_fb_draw_rect_outline

    mov x0, #80
    mov x1, #516
    adr x2, llm_txt_aina
    LOAD32 w3, C_BLUE
    mov w4, #32
    bl gui_fb_draw_text_aa

    adrp x9, g_llm_state
    add x9, x9, :lo12:g_llm_state
    ldr w19, [x9]
    cmp w19, #1
    b.eq lr_think
    cmp w19, #2
    b.eq lr_reply
    cmp w19, #3
    b.eq lr_error
    // state 0: idle
    mov x0, #80
    mov x1, #600
    adr x2, llm_txt_ready
    LOAD32 w3, C_PAPER
    mov w4, #48
    bl gui_fb_draw_text_aa
    b lr_reply_done
lr_think:
    mov x0, #80
    mov x1, #600
    adr x2, llm_txt_thinking
    LOAD32 w3, C_BLUE
    mov w4, #56
    bl gui_fb_draw_text_aa
    b lr_reply_done
lr_reply:
    mov x0, #80
    mov x1, #600
    adrp x2, g_llm_reply
    add x2, x2, :lo12:g_llm_reply
    LOAD32 w3, C_PAPER
    mov w4, #56
    bl gui_fb_draw_text_aa
    b lr_reply_done
lr_error:
    mov x0, #80
    mov x1, #600
    adr x2, llm_txt_error
    LOAD32 w3, C_ORANGE
    mov w4, #52
    bl gui_fb_draw_text_aa
lr_reply_done:
    mov x0, #80
    mov x1, #1110
    adr x2, llm_txt_try
    LOAD32 w3, C_MUTED
    mov w4, #36
    bl gui_fb_draw_text_aa

    // ---- On-screen keyboard --------------------------------------------
    adrp x9, g_llm_layout
    add x9, x9, :lo12:g_llm_layout
    ldr w19, [x9]
    mov x0, #26
    mov x1, #KB_Y0
    mov w0, w19
    mov w1, #0
    bl llm_keyboard_row_ptr
    mov x2, x0
    mov x0, #26
    mov x1, #KB_Y0
    mov x3, #10
    LOAD32 w4, C_PAPER
    LOAD32 w5, C_INK
    mov x6, #72
    bl llm_draw_row

    mov x0, #96
    mov x1, #(KB_Y0 + KB_PITCH_Y)
    mov w0, w19
    mov w1, #1
    bl llm_keyboard_row_ptr
    mov x2, x0
    mov x0, #96
    mov x1, #(KB_Y0 + KB_PITCH_Y)
    mov x3, #9
    LOAD32 w4, C_PAPER
    LOAD32 w5, C_INK
    mov x6, #72
    bl llm_draw_row

    mov x0, #166
    mov x1, #(KB_Y0 + 2 * KB_PITCH_Y)
    mov w0, w19
    mov w1, #2
    bl llm_keyboard_row_ptr
    mov x2, x0
    mov x0, #166
    mov x1, #(KB_Y0 + 2 * KB_PITCH_Y)
    mov x3, #7
    LOAD32 w4, C_PAPER
    LOAD32 w5, C_INK
    mov x6, #72
    bl llm_draw_row

    // SHIFT key at the left, DEL at the end of row 2.
    mov x0, #24
    mov x1, #(KB_Y0 + 2 * KB_PITCH_Y)
    mov x2, #130
    mov x3, #KB_KEY_H
    LOAD32 w4, C_SLATE
    LOAD32 w5, C_PAPER
    adr x6, llm_txt_shift
    mov w7, #40
    bl llm_draw_key

    mov x0, #1146
    mov x1, #(KB_Y0 + 2 * KB_PITCH_Y)
    mov x2, #244
    mov x3, #KB_KEY_H
    LOAD32 w4, C_SLATE
    LOAD32 w5, C_PAPER
    adr x6, llm_txt_del
    mov w7, #48
    bl llm_draw_key

    // Row 3: layout toggle / SPACE / CLEAR / ASK.
    mov x0, #24
    mov x1, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov x2, #146
    mov x3, #KB_KEY_H
    LOAD32 w4, C_SLATE
    LOAD32 w5, C_PAPER
    adr x6, llm_txt_layout_num
    cmp w19, #2
    adr x9, llm_txt_layout_abc
    csel x6, x9, x6, hs
    mov w7, #40
    bl llm_draw_key

    mov x0, #180
    mov x1, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov x2, #520
    mov x3, #KB_KEY_H
    LOAD32 w4, C_PAPER
    LOAD32 w5, C_INK
    adr x6, llm_txt_space
    mov w7, #52
    bl llm_draw_key

    mov x0, #720
    mov x1, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov x2, #260
    mov x3, #KB_KEY_H
    LOAD32 w4, C_SLATE
    LOAD32 w5, C_PAPER
    adr x6, llm_txt_clear
    mov w7, #48
    bl llm_draw_key

    mov x0, #1000
    mov x1, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov x2, #412
    mov x3, #KB_KEY_H
    LOAD32 w4, C_BLUE
    LOAD32 w5, C_PAPER
    adr x6, llm_txt_ask
    mov w7, #64
    bl llm_draw_key

    // ---- Footer status --------------------------------------------------
    adrp x9, g_llm_state
    add x9, x9, :lo12:g_llm_state
    ldr w19, [x9]
    adr x2, llm_txt_foot_ready
    cmp w19, #1
    adr x9, llm_txt_foot_busy
    csel x2, x9, x2, eq
    cmp w19, #2
    adr x9, llm_txt_foot_ok
    csel x2, x9, x2, eq
    cmp w19, #3
    adr x9, llm_txt_foot_err
    csel x2, x9, x2, eq
    mov x0, #48
    mov x1, #2310
    LOAD32 w3, C_MUTED
    mov w4, #36
    bl gui_fb_draw_text_aa

    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// llm_app_tap(x0=x, x1=y) -> x0 = hit id
//   HOME=203, DEL=200, CLEAR=201, ASK=202, letter/space=ASCII, miss=-1.
// Header HOME button: x>=1100, y<176.  Keyboard rows start at y=1300.
.global llm_app_tap
.type llm_app_tap, @function
llm_app_tap:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                      // x
    mov x20, x1                      // y

    // HOME button top-right.
    cmp x20, #176
    b.hs lt_keys
    cmp x19, #1100
    b.lo lt_miss
    mov w0, #6
    bl ui_set_screen
    mov x0, #203
    b lt_ret

lt_keys:
    mov w0, w19
    mov w1, w20
    adrp x9, g_llm_layout
    add x9, x9, :lo12:g_llm_layout
    ldr w2, [x9]
    bl ainaui_kb_hit_test
    mov w21, w0
    cbz w21, lt_miss
    cmp w21, #204
    b.eq lt_shift
    cmp w21, #205
    b.eq lt_layout
    cmp w21, #200
    b.eq lt_del
    cmp w21, #201
    b.eq lt_clear
    cmp w21, #202
    b.eq lt_ask
    b lt_append

lt_shift:
    adrp x9, g_llm_layout
    add x9, x9, :lo12:g_llm_layout
    ldr w10, [x9]
    cmp w10, #1
    csel w10, wzr, w10, eq
    cset w10, ne
    str w10, [x9]
    bl fb_ui_render
    mov x0, #204
    b lt_ret

lt_layout:
    adrp x9, g_llm_layout
    add x9, x9, :lo12:g_llm_layout
    ldr w10, [x9]
    cmp w10, #2
    b.eq lt_layout_numbers
    cmp w10, #3
    b.eq lt_layout_qwerty
    mov w10, #2
    b lt_layout_store
lt_layout_numbers:
    mov w10, #3
    b lt_layout_store
lt_layout_qwerty:
    mov w10, #0
lt_layout_store:
    str w10, [x9]
    bl fb_ui_render
    mov x0, #205
    b lt_ret

lt_append:
    adrp x9, g_llm_len
    add x9, x9, :lo12:g_llm_len
    ldr w10, [x9]
    cmp w10, #LLM_MAX_PROMPT
    b.hs lt_miss
    adrp x11, g_llm_prompt
    add x11, x11, :lo12:g_llm_prompt
    strb w21, [x11, x10]
    add w10, w10, #1
    str w10, [x9]
    strb wzr, [x11, x10]
    adrp x9, g_llm_layout
    add x9, x9, :lo12:g_llm_layout
    ldr w10, [x9]
    cmp w10, #1
    b.ne 1f
    str wzr, [x9]                    // SHIFT is one-shot.
1:
    bl llm_clear_reply
    bl fb_ui_render
    mov x0, x21
    b lt_ret

lt_del:
    adrp x9, g_llm_len
    add x9, x9, :lo12:g_llm_len
    ldr w10, [x9]
    cbz w10, lt_del_none
    sub w10, w10, #1
    str w10, [x9]
    adrp x11, g_llm_prompt
    add x11, x11, :lo12:g_llm_prompt
    strb wzr, [x11, x10]
    bl llm_clear_reply
    bl fb_ui_render
lt_del_none:
    mov x0, #200
    b lt_ret

lt_clear:
    adrp x9, g_llm_len
    add x9, x9, :lo12:g_llm_len
    str wzr, [x9]
    adrp x9, g_llm_prompt
    add x9, x9, :lo12:g_llm_prompt
    strb wzr, [x9]
    bl llm_clear_reply
    bl fb_ui_render
    mov x0, #201
    b lt_ret

lt_ask:
    adrp x9, g_llm_len
    add x9, x9, :lo12:g_llm_len
    ldr w10, [x9]
    cbz w10, lt_ask_empty
    // Show THINKING while the resident daemon runs the transformer.
    adrp x9, g_llm_state
    add x9, x9, :lo12:g_llm_state
    mov w10, #1
    str w10, [x9]
    bl fb_ui_render                  // show THINKING while the daemon runs
    adrp x0, g_llm_prompt
    add x0, x0, :lo12:g_llm_prompt
    bl llm_host_query
    mov w21, w0
    cbnz w21, lt_ask_fail

    // Copy daemon reply (SHM_REPLY) + continuation (SHM_GEN) into BSS.
    movz x9, #0x5800, lsl #16
    add x0, x9, #0x60                // SHM_REPLY
    adrp x1, g_llm_reply
    add x1, x1, :lo12:g_llm_reply
    mov x2, #96
    bl llm_copy_cstr
    movz x9, #0x5800, lsl #16
    add x0, x9, #0x100               // SHM_GEN
    adrp x1, g_llm_gen
    add x1, x1, :lo12:g_llm_gen
    mov x2, #64
    bl llm_copy_cstr
    adrp x9, g_llm_state
    add x9, x9, :lo12:g_llm_state
    mov w10, #2
    str w10, [x9]
    b lt_ask_render

lt_ask_fail:
    adrp x9, g_llm_reply
    add x9, x9, :lo12:g_llm_reply
    strb wzr, [x9]
    adrp x9, g_llm_state
    add x9, x9, :lo12:g_llm_state
    mov w10, #3
    str w10, [x9]
lt_ask_render:
    bl fb_ui_render
lt_ask_empty:
    mov x0, #202
    b lt_ret

lt_miss:
    mov x0, #-1
lt_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
