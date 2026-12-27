// gui/widgets/keyboard.S — Reusable āinaUI on-screen QWERTY keyboard hit-tester.
// Shared by Stoundi chat, future search, notes, and Wi-Fi password entry.
// Zero direct hal/kernel calls; pure geometry derived from panel layout tokens.
//
// Return codes (matching existing Stoundi/LLM app contract):
//   0         = miss
//   'a'..'z'  = letter key (ASCII)
//   32        = SPACE
//   200       = DEL
//   201       = CLEAR
//   202       = SUBMIT / ASK
//   203       = BACK / HOME (handled by screen header)

.include "include/asm_macros.inc"

.equ KB_Y0,        1300
.equ KB_KEY_W,     128
.equ KB_KEY_H,     220
.equ KB_PITCH_X,   140
.equ KB_PITCH_Y,   240

.equ KB_HIT_SPACE, 32
.equ KB_HIT_DEL,   200
.equ KB_HIT_CLEAR, 201
.equ KB_HIT_ASK,   202

.section .rodata
.balign 4
kb_row0: .ascii "qwertyuiop"
kb_row1: .ascii "asdfghjkl"
kb_row2: .ascii "zxcvbnm"

.section .text

// internal: hit_row(w0=tap_x, w1=tap_y, w2=start_x, w3=row_y, x4=letters, w5=count) -> w0 = char or 0
.type kb_hit_row, @function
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

// ainaui_kb_hit_test(w0 = tap_x, w1 = tap_y) -> w0 = keycode / hit_id (0 if miss)
FUNC_BEGIN ainaui_kb_hit_test
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0
    mov w20, w1

    // Row 0: 10 keys starting at x=26, y=KB_Y0
    mov w2, #26
    mov w3, #KB_Y0
    ADR_ABS x4, kb_row0
    mov w5, #10
    bl kb_hit_row
    cbnz w0, kb_ret

    // Row 1: 9 keys starting at x=96, y=KB_Y0+240
    mov w0, w19
    mov w1, w20
    mov w2, #96
    mov w3, #(KB_Y0 + KB_PITCH_Y)
    ADR_ABS x4, kb_row1
    mov w5, #9
    bl kb_hit_row
    cbnz w0, kb_ret

    // Row 2: 7 keys starting at x=166, y=KB_Y0+480, plus DEL on right (x=1146..1390)
    mov w0, w19
    mov w1, w20
    mov w2, #166
    mov w3, #(KB_Y0 + 2 * KB_PITCH_Y)
    ADR_ABS x4, kb_row2
    mov w5, #7
    bl kb_hit_row
    cbnz w0, kb_ret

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
    mov w2, #26
    mov w3, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov w4, #280
    mov w5, #KB_KEY_H
    bl lib_rect_contains
    cbnz w0, 2f

    mov w0, w19
    mov w1, w20
    mov w2, #326
    mov w3, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov w4, #684
    mov w5, #KB_KEY_H
    bl lib_rect_contains
    cbnz w0, 3f

    mov w0, w19
    mov w1, w20
    mov w2, #1030
    mov w3, #(KB_Y0 + 3 * KB_PITCH_Y)
    mov w4, #384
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
kb_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_kb_hit_test
