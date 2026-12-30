// gui/core/dirty.S — Dirty-rectangle tracking for āinaUI (#401).
//
// Adopts LVGL's dirty-area redraw model in pure AArch64 assembly:
//   - Avoids copying the full 1440x2560x4 (14.7 MiB) backbuffer on small updates.
//   - Maintains a single clamped axis-aligned bounding box (x0, y0, x1, y1)
//     in .bss (zero heap allocation, naturally aligned for SCTLR_EL1.A).
//   - Zero hal/ or MMIO dependencies.
//
// Out-rect layout for ainaui_dirty_get(x0 = out_rect):
//   +0x00 u32 x
//   +0x04 u32 y
//   +0x08 u32 w
//   +0x0C u32 h

.include "include/asm_macros.inc"

.section .bss
BSS_U32 g_dirty_valid
BSS_U32 g_dirty_x0
BSS_U32 g_dirty_y0
BSS_U32 g_dirty_x1
BSS_U32 g_dirty_y1
BSS_U32 g_dirty_bounds_w
BSS_U32 g_dirty_bounds_h

.section .text

// ainaui_dirty_reset(w0 = screen_w, w1 = screen_h)
// Sets clamping bounds (0 = unclamped) and clears any pending dirty rect.
FUNC_BEGIN ainaui_dirty_reset
    ADR_ABS x9, g_dirty_bounds_w
    str w0, [x9]
    ADR_ABS x9, g_dirty_bounds_h
    str w1, [x9]
    b ainaui_dirty_clear
FUNC_END ainaui_dirty_reset

// ainaui_dirty_clear()
FUNC_BEGIN ainaui_dirty_clear
    ADR_ABS x9, g_dirty_valid
    str wzr, [x9]
    ADR_ABS x9, g_dirty_x0
    str wzr, [x9]
    ADR_ABS x9, g_dirty_y0
    str wzr, [x9]
    ADR_ABS x9, g_dirty_x1
    str wzr, [x9]
    ADR_ABS x9, g_dirty_y1
    str wzr, [x9]
    ret
FUNC_END ainaui_dirty_clear

// ainaui_dirty_mark(w0 = x, w1 = y, w2 = w, w3 = h)
// Unions [x, y, w, h] into the pending dirty bounding box, clipped to bounds.
// Signed x/y and non-positive w/h are handled safely.
FUNC_BEGIN ainaui_dirty_mark
    cmp w2, #0
    b.le dm_done
    cmp w3, #0
    b.le dm_done

    // Compute signed [nx0, ny0, nx1, ny1]
    mov w4, w0                       // nx0 = x
    mov w5, w1                       // ny0 = y
    add w6, w0, w2                   // nx1 = x + w
    add w7, w1, w3                   // ny1 = y + h

    // Clamp left/top to 0
    cmp w4, #0
    csel w4, wzr, w4, lt
    cmp w5, #0
    csel w5, wzr, w5, lt

    // Clamp right/bottom to bounds if configured (> 0)
    ADR_ABS x9, g_dirty_bounds_w
    ldr w10, [x9]
    cbz w10, 1f
    cmp w6, w10
    csel w6, w10, w6, gt
1:
    ADR_ABS x9, g_dirty_bounds_h
    ldr w10, [x9]
    cbz w10, 2f
    cmp w7, w10
    csel w7, w10, w7, gt
2:
    // Reject empty rect after clamping
    cmp w6, w4
    b.le dm_done
    cmp w7, w5
    b.le dm_done

    ADR_ABS x9, g_dirty_valid
    ldr w10, [x9]
    cbnz w10, dm_union

    // First dirty mark
    mov w10, #1
    str w10, [x9]
    ADR_ABS x9, g_dirty_x0
    str w4, [x9]
    ADR_ABS x9, g_dirty_y0
    str w5, [x9]
    ADR_ABS x9, g_dirty_x1
    str w6, [x9]
    ADR_ABS x9, g_dirty_y1
    str w7, [x9]
    ret

dm_union:
    ADR_ABS x9, g_dirty_x0
    ldr w10, [x9]
    cmp w4, w10
    csel w10, w4, w10, lt
    str w10, [x9]

    ADR_ABS x9, g_dirty_y0
    ldr w10, [x9]
    cmp w5, w10
    csel w10, w5, w10, lt
    str w10, [x9]

    ADR_ABS x9, g_dirty_x1
    ldr w10, [x9]
    cmp w6, w10
    csel w10, w6, w10, gt
    str w10, [x9]

    ADR_ABS x9, g_dirty_y1
    ldr w10, [x9]
    cmp w7, w10
    csel w10, w7, w10, gt
    str w10, [x9]

dm_done:
    ret
FUNC_END ainaui_dirty_mark

// ainaui_dirty_get(x0 = out_rect_or_0) -> w0 = 1 if dirty, 0 if clean
// If x0 != 0 and dirty, writes { u32 x, u32 y, u32 w, u32 h }.
FUNC_BEGIN ainaui_dirty_get
    ADR_ABS x9, g_dirty_valid
    ldr w10, [x9]
    cbz w10, 1f
    cbz x0, 2f

    ADR_ABS x9, g_dirty_x0
    ldr w4, [x9]
    ADR_ABS x9, g_dirty_y0
    ldr w5, [x9]
    ADR_ABS x9, g_dirty_x1
    ldr w6, [x9]
    ADR_ABS x9, g_dirty_y1
    ldr w7, [x9]

    sub w6, w6, w4                   // w = x1 - x0
    sub w7, w7, w5                   // h = y1 - y0
    str w4, [x0, #0]
    str w5, [x0, #4]
    str w6, [x0, #8]
    str w7, [x0, #12]
2:
    mov w0, #1
    ret
1:
    mov w0, #0
    ret
FUNC_END ainaui_dirty_get
