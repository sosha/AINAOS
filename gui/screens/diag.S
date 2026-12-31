// gui/screens/diag.S — Modular āinaUI Diagnostics screen (screen 0, #360).
// Pure screen_mgr descriptor gated by runtime g_diag_mode (single binary!).
//   - HOME button (24, 24, 200, 120) -> returns to screen 6 (āinaUI Home)

.include "include/asm_macros.inc"

.equ DIAG_SCREEN_ID,      0
.equ HOME_SCREEN_ID,      6
.equ DIAG_HIT_HOME,       204
.equ DIAG_HIT_NONE,       0

.section .bss
BSS_U32 g_diag_enter_count

.section .data
.balign 8
.global g_diag_screen_desc
.type g_diag_screen_desc, @object
g_diag_screen_desc:
    .word DIAG_SCREEN_ID
    .word 0
    .quad diag_screen_on_enter
    .quad 0                          // on_render
    .quad diag_screen_on_tap
    .quad 0                          // on_key
    .quad 0                          // on_tick
.size g_diag_screen_desc, 48

.section .text

FUNC_BEGIN diag_screen_on_enter
    ADR_ABS x9, g_diag_enter_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ret
FUNC_END diag_screen_on_enter

FUNC_BEGIN diag_screen_get_enter_count
    ADR_ABS x9, g_diag_enter_count
    ldr w0, [x9]
    ret
FUNC_END diag_screen_get_enter_count

// diag_screen_on_tap(w0 = tap_x, w1 = tap_y) -> w0 = hit_id
FUNC_BEGIN diag_screen_on_tap
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    mov w2, #24
    mov w3, #24
    mov w4, #200
    mov w5, #120
    bl lib_rect_contains
    cbz w0, 1f

    mov w0, #HOME_SCREEN_ID
    bl ainaui_screen_set
    mov w0, #DIAG_HIT_HOME
    b 2f
1:
    mov w0, #DIAG_HIT_NONE
2:
    ldp x29, x30, [sp], #16
    ret
FUNC_END diag_screen_on_tap
