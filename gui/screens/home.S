// gui/screens/home.S — Modular āinaUI Home screen (screen 6, #360).
// Frame-safe screen_mgr descriptor dispatching tile taps cleanly:
//   - Stoundi tile   (48, 400, 1344, 240)  -> switches to screen 12 (Stoundi)
//   - Settings tile  (48, 700, 1344, 240)  -> switches to screen 11 (Settings)
//   - Diag tile      (48, 1000, 1344, 240) -> switches to screen 0 ONLY if diag=1
// Zero direct hal/ or MMIO calls; uses lib_rect_contains + ainaui_screen_switch.

.include "include/asm_macros.inc"

// Older standalone UI harnesses link Home without kernel/cap.S. In a full
// system these weak hooks resolve to the live APP.STOUNDI capability entry.
.weak cap_id_stoundi
.weak cap_invoke

.equ HOME_SCREEN_ID,      6
.equ DIAG_SCREEN_ID,      0
.equ SETTINGS_SCREEN_ID,  11
.equ STOUNDI_SCREEN_ID,   12

.equ HOME_HIT_STOUNDI,    47
.equ HOME_HIT_SETTINGS,   28
.equ HOME_HIT_DIAG,       29
.equ HOME_HIT_NONE,       0

.section .bss
BSS_U32 g_home_enter_count

.section .data
.balign 8
.global g_home_screen_desc
.type g_home_screen_desc, @object
g_home_screen_desc:
    .word HOME_SCREEN_ID
    .word 0
    .quad home_on_enter
    .quad 0                          // on_render (bound when fb_draw active)
    .quad home_on_tap
    .quad 0                          // on_key
    .quad 0                          // on_tick
.size g_home_screen_desc, 48

.section .text

FUNC_BEGIN home_on_enter
    ADR_ABS x9, g_home_enter_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ret
FUNC_END home_on_enter

FUNC_BEGIN home_get_enter_count
    ADR_ABS x9, g_home_enter_count
    ldr w0, [x9]
    ret
FUNC_END home_get_enter_count

// home_on_tap(w0 = tap_x, w1 = tap_y) -> w0 = hit_id
FUNC_BEGIN home_on_tap
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0
    mov w20, w1

    // Stoundi tile: (48, 400, 1344, 240)
    mov w2, #48
    mov w3, #400
    mov w4, #1344
    mov w5, #240
    bl lib_rect_contains
    cbnz w0, 1f

    // Settings tile: (48, 700, 1344, 240)
    mov w0, w19
    mov w1, w20
    mov w2, #48
    mov w3, #700
    mov w4, #1344
    mov w5, #240
    bl lib_rect_contains
    cbnz w0, 2f

    // Diagnostics tile: (48, 1000, 1344, 240) — gated by runtime g_diag_mode
    mov w0, w19
    mov w1, w20
    mov w2, #48
    mov w3, #1000
    mov w4, #1344
    mov w5, #240
    bl lib_rect_contains
    cbnz w0, 3f

    mov w0, #HOME_HIT_NONE
    b 9f

1:
    ADR_ABS x0, cap_id_stoundi
    cbz x0, 5f
    mov x1, #2                       // GUI tap caller class
    bl cap_invoke
    cbnz x0, 4f
5:
    mov w0, #STOUNDI_SCREEN_ID
    bl ainaui_screen_set
    mov w0, #HOME_HIT_STOUNDI
    b 9f

2:
    mov w0, #SETTINGS_SCREEN_ID
    bl ainaui_screen_set
    mov w0, #HOME_HIT_SETTINGS
    b 9f

3:
    bl diag_is_enabled
    cbz w0, 4f
    mov w0, #DIAG_SCREEN_ID
    bl ainaui_screen_set
    mov w0, #HOME_HIT_DIAG
    b 9f
4:
    mov w0, #HOME_HIT_NONE
9:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END home_on_tap
