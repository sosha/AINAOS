// gui/core/screen_mgr.S — Frame-safe, table-driven screen dispatcher for āinaUI.
//
// Kills the 2026-12-21 screen_11_tap PC=0x0 crash class permanently:
//   ALL screen callbacks (on_enter, on_render, on_tap, on_key, on_tick) are
//   invoked strictly via `blr` inside balanced AAPCS64 frames — NEVER tail-branched
//   across a caller's frame!
//
// struct ainaui_screen_desc (48 bytes, naturally aligned):
//   0x00 u32 id
//   0x04 u32 flags
//   0x08 fn  on_enter()
//   0x10 fn  on_render()
//   0x18 fn  on_tap(w0 = x, w1 = y) -> w0 = hit_id
//   0x20 fn  on_key(w0 = keycode) -> w0 = handled (0/1)
//   0x28 fn  on_tick()

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ SCR_OFF_ID_U32,       0x00
.equ SCR_OFF_FLAGS_U32,    0x04
.equ SCR_OFF_ENTER_U64,    0x08
.equ SCR_OFF_RENDER_U64,   0x10
.equ SCR_OFF_TAP_U64,      0x18
.equ SCR_OFF_KEY_U64,      0x20
.equ SCR_OFF_TICK_U64,     0x28
.equ SCR_DESC_SIZE,        48

.equ SCR_MAX_REG,          16

.section .bss
.balign 8
g_scr_table:
    .zero (SCR_MAX_REG * 8)          // pointers to registered ainaui_screen_desc
BSS_U32 g_scr_count
BSS_U32 g_scr_active_id

.section .text

// ainaui_screen_mgr_init() -> resets registry and active screen to 0
FUNC_BEGIN ainaui_screen_mgr_init
    ADR_ABS x9, g_scr_count
    str wzr, [x9]
    ADR_ABS x9, g_scr_active_id
    str wzr, [x9]
    ADR_ABS x9, g_scr_table
    mov x10, #SCR_MAX_REG
1:
    str xzr, [x9], #8
    subs x10, x10, #1
    b.ne 1b
    ret
FUNC_END ainaui_screen_mgr_init

// ainaui_screen_register(x0 = const struct ainaui_screen_desc *) -> w0 = E_OK / ENOSPC
FUNC_BEGIN ainaui_screen_register
    cbz x0, 1f
    ADR_ABS x9, g_scr_count
    ldr w10, [x9]
    cmp w10, #SCR_MAX_REG
    b.hs 2f
    ADR_ABS x11, g_scr_table
    str x0, [x11, x10, lsl #3]
    add w10, w10, #1
    str w10, [x9]
    mov w0, #E_OK
    ret
1:
    mov w0, #EINVAL
    ret
2:
    mov w0, #ENOSPC
    ret
FUNC_END ainaui_screen_register

// internal helper: find_screen(w0 = id) -> x0 = desc* or 0
.type find_screen, @function
find_screen:
    ADR_ABS x9, g_scr_count
    ldr w10, [x9]
    ADR_ABS x11, g_scr_table
    mov w12, #0
1:
    cmp w12, w10
    b.hs 2f
    ldr x13, [x11, x12, lsl #3]
    cbz x13, 3f
    ldr w14, [x13, #SCR_OFF_ID_U32]
    cmp w14, w0
    b.eq 4f
3:
    add w12, w12, #1
    b 1b
2:
    mov x0, #0
    ret
4:
    mov x0, x13
    ret

// ainaui_screen_set(w0 = id) -> w0 = E_OK / ENOENT (calls on_enter via blr)
FUNC_BEGIN ainaui_screen_set
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0
    bl find_screen
    cbz x0, 1f
    mov x20, x0
    ADR_ABS x9, g_scr_active_id
    str w19, [x9]
    ldr x10, [x20, #SCR_OFF_ENTER_U64]
    cbz x10, 2f
    blr x10
2:
    mov w0, #E_OK
    b 3f
1:
    mov w0, #ENOENT
3:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_screen_set

// ainaui_screen_get() -> w0 = active screen id
FUNC_BEGIN ainaui_screen_get
    ADR_ABS x9, g_scr_active_id
    ldr w0, [x9]
    ret
FUNC_END ainaui_screen_get

// ainaui_screen_render() -> invokes active screen's on_render via blr
FUNC_BEGIN ainaui_screen_render
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADR_ABS x9, g_scr_active_id
    ldr w0, [x9]
    bl find_screen
    cbz x0, 1f
    ldr x10, [x0, #SCR_OFF_RENDER_U64]
    cbz x10, 1f
    blr x10
1:
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_screen_render

// ainaui_screen_tap(w0 = x, w1 = y) -> w0 = hit_id (0 if unhandled)
FUNC_BEGIN ainaui_screen_tap
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0
    mov w20, w1
    ADR_ABS x9, g_scr_active_id
    ldr w0, [x9]
    bl find_screen
    cbz x0, 1f
    ldr x10, [x0, #SCR_OFF_TAP_U64]
    cbz x10, 1f
    mov w0, w19
    mov w1, w20
    blr x10
    b 2f
1:
    mov w0, #0
2:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_screen_tap
