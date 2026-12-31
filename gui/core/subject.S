// gui/core/subject.S — Lightweight reactive Subjects for āinaUI (#402).
//
// Adopts LVGL v9's Subject pattern in pure AArch64 assembly:
//   - Static fixed-capacity pool in .bss (zero heap allocation).
//   - Updating a subject with a NEW value bumps its version, marks its bound
//     widget rect dirty via ainaui_dirty_mark(), and calls an optional observer
//     callback strictly via `blr` (balanced AAPCS64 frame).
//   - Setting an UNCHANGED value is a no-op (no version bump, no dirty mark,
//     no observer call).
//
// struct ainaui_subject_desc (40 bytes, 8-byte aligned):
//   0x00 u32 id
//   0x04 u32 type         (0 = u32, 1 = ptr)
//   0x08 u64 value_or_ptr (initial value)
//   0x10 u32 version      (initialized to 0 on register)
//   0x14 u32 flags
//   0x18 u64 observer_cb  (optional fn(w0 = id, x1 = value_or_ptr))
//   0x20 u64 rect_ptr     (optional ptr to { u32 x, u32 y, u32 w, u32 h })

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ SUBJ_OFF_ID_U32,      0x00
.equ SUBJ_OFF_TYPE_U32,    0x04
.equ SUBJ_OFF_VAL_U64,     0x08
.equ SUBJ_OFF_VER_U32,     0x10
.equ SUBJ_OFF_FLAGS_U32,   0x14
.equ SUBJ_OFF_OBS_U64,     0x18
.equ SUBJ_OFF_RECT_U64,    0x20
.equ SUBJ_ENTRY_SIZE,      40

.equ SUBJ_MAX_COUNT,       32

.section .bss
.balign 8
g_subj_pool:
    .zero (SUBJ_MAX_COUNT * SUBJ_ENTRY_SIZE)
BSS_U32 g_subj_count

.section .text

// ainaui_subject_init()
FUNC_BEGIN ainaui_subject_init
    ADR_ABS x9, g_subj_count
    str wzr, [x9]
    ADR_ABS x9, g_subj_pool
    mov x10, #(SUBJ_MAX_COUNT * SUBJ_ENTRY_SIZE)
1:
    cbz x10, 2f
    str xzr, [x9], #8
    sub x10, x10, #8
    b 1b
2:
    ret
FUNC_END ainaui_subject_init

// internal helper: subj_find(w0 = id) -> x0 = entry* or 0
.type subj_find, @function
subj_find:
    ADR_ABS x9, g_subj_count
    ldr w10, [x9]
    ADR_ABS x11, g_subj_pool
    mov w12, #0
1:
    cmp w12, w10
    b.hs 2f
    ldr w13, [x11, #SUBJ_OFF_ID_U32]
    cmp w13, w0
    b.eq 3f
    add x11, x11, #SUBJ_ENTRY_SIZE
    add w12, w12, #1
    b 1b
2:
    mov x0, #0
    ret
3:
    mov x0, x11
    ret

// ainaui_subject_register(x0 = const struct ainaui_subject_desc *) -> w0 = E_OK / EINVAL / ENOSPC
FUNC_BEGIN ainaui_subject_register
    cbz x0, sr_einval
    ADR_ABS x9, g_subj_count
    ldr w10, [x9]
    cmp w10, #SUBJ_MAX_COUNT
    b.hs sr_enospc

    ADR_ABS x11, g_subj_pool
    mov x12, #SUBJ_ENTRY_SIZE
    madd x11, x10, x12, x11

    // Copy 40 bytes (5 x u64) from desc into pool slot
    ldr x13, [x0, #0x00]
    str x13, [x11, #0x00]
    ldr x13, [x0, #0x08]
    str x13, [x11, #0x08]
    ldr x13, [x0, #0x10]
    str x13, [x11, #0x10]
    ldr x13, [x0, #0x18]
    str x13, [x11, #0x18]
    ldr x13, [x0, #0x20]
    str x13, [x11, #0x20]

    // Ensure initial version starts at 0
    str wzr, [x11, #SUBJ_OFF_VER_U32]

    add w10, w10, #1
    str w10, [x9]
    mov w0, #E_OK
    ret
sr_einval:
    mov w0, #EINVAL
    ret
sr_enospc:
    mov w0, #ENOSPC
    ret
FUNC_END ainaui_subject_register

// internal helper: subj_notify(x0 = entry*, w1 = id, x2 = new_val)
.type subj_notify, @function
subj_notify:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!

    mov x19, x0                      // entry
    mov w20, w1                      // id
    mov x21, x2                      // new_val

    // Mark bound widget rect dirty (if rect_ptr != 0)
    ldr x9, [x19, #SUBJ_OFF_RECT_U64]
    cbz x9, 1f
    ldr w0, [x9, #0]
    ldr w1, [x9, #4]
    ldr w2, [x9, #8]
    ldr w3, [x9, #12]
    bl ainaui_dirty_mark
1:
    // Invoke optional observer callback via strict blr
    ldr x10, [x19, #SUBJ_OFF_OBS_U64]
    cbz x10, 2f
    mov w0, w20
    mov x1, x21
    blr x10
2:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ainaui_subject_set_u32(w0 = id, w1 = val) -> w0 = E_OK / ENOENT
FUNC_BEGIN ainaui_subject_set_u32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0
    mov w20, w1

    bl subj_find
    cbz x0, ssu_enoent

    ldr x9, [x0, #SUBJ_OFF_VAL_U64]
    cmp w9, w20
    b.eq ssu_ok                      // unchanged: no-op

    uxtw x2, w20
    str x2, [x0, #SUBJ_OFF_VAL_U64]
    ldr w10, [x0, #SUBJ_OFF_VER_U32]
    add w10, w10, #1
    str w10, [x0, #SUBJ_OFF_VER_U32]
    mov w1, w19
    bl subj_notify
ssu_ok:
    mov w0, #E_OK
    b ssu_ret
ssu_enoent:
    mov w0, #ENOENT
ssu_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_subject_set_u32

// ainaui_subject_set_ptr(w0 = id, x1 = ptr) -> w0 = E_OK / ENOENT
FUNC_BEGIN ainaui_subject_set_ptr
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0
    mov x20, x1

    bl subj_find
    cbz x0, ssp_enoent

    ldr x9, [x0, #SUBJ_OFF_VAL_U64]
    cmp x9, x20
    b.eq ssp_ok                      // unchanged: no-op

    str x20, [x0, #SUBJ_OFF_VAL_U64]
    ldr w10, [x0, #SUBJ_OFF_VER_U32]
    add w10, w10, #1
    str w10, [x0, #SUBJ_OFF_VER_U32]
    mov w1, w19
    mov x2, x20
    bl subj_notify
ssp_ok:
    mov w0, #E_OK
    b ssp_ret
ssp_enoent:
    mov w0, #ENOENT
ssp_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_subject_set_ptr

// ainaui_subject_get_u32(w0 = id) -> w0 = value (0 if missing)
FUNC_BEGIN ainaui_subject_get_u32
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl subj_find
    cbz x0, 1f
    ldr w0, [x0, #SUBJ_OFF_VAL_U64]
    b 2f
1:
    mov w0, #0
2:
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_subject_get_u32

// ainaui_subject_get_ptr(w0 = id) -> x0 = ptr (0 if missing)
FUNC_BEGIN ainaui_subject_get_ptr
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl subj_find
    cbz x0, 1f
    ldr x0, [x0, #SUBJ_OFF_VAL_U64]
    b 2f
1:
    mov x0, #0
2:
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_subject_get_ptr

// ainaui_subject_version(w0 = id) -> w0 = version (0 if missing)
FUNC_BEGIN ainaui_subject_version
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl subj_find
    cbz x0, 1f
    ldr w0, [x0, #SUBJ_OFF_VER_U32]
    b 2f
1:
    mov w0, #0
2:
    ldp x29, x30, [sp], #16
    ret
FUNC_END ainaui_subject_version
