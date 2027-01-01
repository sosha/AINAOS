// gui/widgets/keyboard.S — Reusable āinaUI on-screen QWERTY keyboard hit-tester.
// Shared by Stoundi chat, future search, notes, and Wi-Fi password entry.
// Zero direct hal/kernel calls; pure geometry derived from panel layout tokens.

// Return codes (matching existing Stoundi/LLM app contract):
//   0         = miss
//   'a'..'z'  = letter key (ASCII)
//   32        = SPACE
//   200       = DEL
//   201       = CLEAR
//   202       = SUBMIT / ASK
//   203       = BACK / HOME (handled by screen header)

.include "include/asm_macros.inc"

// Keyboard row definitions (ASCII text strings for each layout mode)

.equ KB_Y0,        1300
.equ KB_KEY_W,     128
.equ KB_KEY_H,     220
.equ KB_PITCH_X,   140
.equ KB_PITCH_Y,   240

.equ KB_HIT_SPACE, 32
.equ KB_HIT_DEL,   200
.equ KB_HIT_CLEAR, 201
.equ KB_HIT_ASK,   202
.equ KB_HIT_SHIFT, 204
.equ KB_HIT_LAYOUT,205

.section .rodata
.balign 4
.global kb_row0
.type kb_row0, @object
kb_row0:
    .ascii "qwertyuiop"
.global kb_row1
.type kb_row1, @object
kb_row1:
    .ascii "asdfghjkl"
.global kb_row2
.type kb_row2, @object
kb_row2:
    .ascii "zxcvbnm"

// Shift state rows (upper case letters)
.global kb_row0_shift
.type kb_row0_shift, @object
kb_row0_shift:
    .ascii "QWERTYUIOP"
.global kb_row1_shift
.type kb_row1_shift, @object
kb_row1_shift:
    .ascii "ASDFGHJKL"
.global kb_row2_shift
.type kb_row2_shift, @object
kb_row2_shift:
    .ascii "ZXCVBNM"

// Symbols rows
.global kb_row0_sym
.type kb_row0_sym, @object
kb_row0_sym:
    .ascii "1234567890"
.global kb_row1_sym
.type kb_row1_sym, @object
kb_row1_sym:
    .ascii "@#$%&-+=/"
.global kb_row2_sym
.type kb_row2_sym, @object
kb_row2_sym:
    .ascii "()[]{}:"

// Numbers rows (same as base for single-finger entry)
.global kb_row0_num
.type kb_row0_num, @object
kb_row0_num:
    .ascii "1234567890"
.global kb_row1_num
.type kb_row1_num, @object
kb_row1_num:
    .ascii "-/:;()$&@"
.global kb_row2_num
.type kb_row2_num, @object
kb_row2_num:
    .ascii "#*+.,!?"

.section .text
.global kb_hit_row
.type kb_hit_row, @function
// internal: hit_row(w0=tap_x, w1=tap_y, w2=start_x, w3=row_y, x4=letters, w5=count) -> w0 = char or 0
kb_hit_row:
    cmp w1, w3
    b.lt 9f
    add w6, w3, #KB_KEY_H
    cmp w1, w6
    b.ge 9f
    cmp w0, w2
    b.lt 9f
    sub w7, w0, w2                   // dx
    mov w8, #KB_PITCH_X
    udiv w9, w7, w8                  // col
    cmp w9, w5
    b.hs 9f
    msub w10, w9, w8, w7             // dx % pitch_x
    cmp w10, #KB_KEY_W
    b.hs 9f                          // inside gutter gap
    ldrb w0, [x4, x9]
    ret
9:
    mov w0, #0
    ret

.global ainaui_kb_hit_test
.type ainaui_kb_hit_test, @function
// ainaui_kb_hit_test(w0 = tap_x, w1 = tap_y, w2 = layout_mode) -> w0 = keycode / hit_id (0 if miss)
// layout_mode: 0=QWERTY, 1=SHIFT, 2=SYMBOLS, 3=NUMBERS
ainaui_kb_hit_test:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov w19, w0
    mov w20, w1
    mov w21, w2                        // layout mode: 0=QWERTY, 1=SHIFT, 2=SYMBOLS, 3=NUMBERS

    // Row 0: 10 keys starting at x=26, y=KB_Y0
    mov w2, #26
    mov w3, #KB_Y0
    cmp w21, #1
    b.eq kb_row0_upper
    cmp w21, #2
    b.eq kb_row0_symbols
    cmp w21, #3
    b.eq kb_row0_numbers
    ADR_ABS x4, kb_row0
    b kb_row0_ready
kb_row0_upper:
    ADR_ABS x4, kb_row0_shift
    b kb_row0_ready
kb_row0_symbols:
    ADR_ABS x4, kb_row0_sym
    b kb_row0_ready
kb_row0_numbers:
    ADR_ABS x4, kb_row0_num
kb_row0_ready:
    mov w5, #10
    bl kb_hit_row
    cbnz w0, kb_ret

    // Row 1: 9 keys starting at x=96, y=KB_Y0+240
    mov w0, w19
    mov w1, w20
    mov w2, #96
    mov w3, #(KB_Y0 + KB_PITCH_Y)
    cmp w21, #1
    b.eq kb_row1_upper
    cmp w21, #2
    b.eq kb_row1_symbols
    cmp w21, #3
    b.eq kb_row1_numbers
    ADR_ABS x4, kb_row1
    b kb_row1_ready
kb_row1_upper:
    ADR_ABS x4, kb_row1_shift
    b kb_row1_ready
kb_row1_symbols:
    ADR_ABS x4, kb_row1_sym
    b kb_row1_ready
kb_row1_numbers:
    ADR_ABS x4, kb_row1_num
kb_row1_ready:
    mov w5, #9
    bl kb_hit_row
    cbnz w0, kb_ret

    // Row 2: 7 keys starting at x=166, plus SHIFT at left and DEL at right.
    mov w0, w19
    mov w1, w20
    mov w2, #166
    mov w3, #(KB_Y0 + 2 * KB_PITCH_Y)
    cmp w21, #1
    b.eq kb_row2_upper
    cmp w21, #2
    b.eq kb_row2_symbols
    cmp w21, #3
    b.eq kb_row2_numbers
    ADR_ABS x4, kb_row2
    b kb_row2_ready
kb_row2_upper:
    ADR_ABS x4, kb_row2_shift
    b kb_row2_ready
kb_row2_symbols:
    ADR_ABS x4, kb_row2_sym
    b kb_row2_ready
kb_row2_numbers:
    ADR_ABS x4, kb_row2_num
kb_row2_ready:
    mov w5, #7
    bl kb_hit_row
    cbnz w0, kb_ret

    // SHIFT toggle at the unused left side of row 2.
    mov w0, w19
    mov w1, w20
    mov w2, #24
    mov w3, #(KB_Y0 + 2 * KB_PITCH_Y)
    mov w4, #130
    mov w5, #KB_KEY_H
    bl lib_rect_contains
    cbnz w0, kb_shift

    // DEL button
    mov w0, w19
    mov w1, w20
    mov w2, #1146
    mov w3, #(KB_Y0 + 2 * KB_PITCH_Y)
    mov w4, #244
    mov w5, #KB_KEY_H
    bl lib_rect_contains
    cbnz w0, 1f

    // Row 3: CLEAR (26..306), SPACE (326..1010), ASK (1030..1414) at y=KB_Y0+720
    mov w0, w19
    mov w1, w20
    mov w2, #24
    mov w3, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov w4, #146
    mov w5, #KB_KEY_H
    bl lib_rect_contains
    cbnz w0, kb_layout

    mov w0, w19
    mov w1, w20
    mov w2, #180
    mov w3, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov w4, #520
    mov w5, #KB_KEY_H
    bl lib_rect_contains
    cbnz w0, 3f

    mov w0, w19
    mov w1, w20
    mov w2, #720
    mov w3, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov w4, #260
    mov w5, #KB_KEY_H
    bl lib_rect_contains
    cbnz w0, 2f

    mov w0, w19
    mov w1, w20
    mov w2, #1000
    mov w3, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov w4, #412
    mov w5, #KB_KEY_H
    bl lib_rect_contains
    cbnz w0, 4f

    mov w0, #0
    b kb_ret
1:  mov w0, #KB_HIT_DEL
    b kb_ret
2:  mov w0, #KB_HIT_CLEAR
    b kb_ret
3:  mov w0, #KB_HIT_SPACE
    b kb_ret
4:  mov w0, #KB_HIT_ASK
    b kb_ret
kb_shift:
    mov w0, #KB_HIT_SHIFT
    b kb_ret
kb_layout:
    mov w0, #KB_HIT_LAYOUT
kb_ret:
    ldr x21, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
