// drivers/input/mtk_kpd_ops.S — Clean keypad/diag-boot-key adapter (#350, #352).
// Decouples runtime diag trigger key detection from hardware register layout.

.include "include/asm_macros.inc"
.include "include/errno.inc"

.section .bss
BSS_U64 g_kpd_read_mask_fn
BSS_U32 g_kpd_diag_key_bit           // active-high bitmask for diag boot key (e.g. VolDown)

.section .text

// mtk_kpd_bind(x0 = read_mask_fn, w1 = diag_key_mask)
FUNC_BEGIN mtk_kpd_bind
    ADR_ABS x9, g_kpd_read_mask_fn
    str x0, [x9]
    ADR_ABS x9, g_kpd_diag_key_bit
    str w1, [x9]
    ret
FUNC_END mtk_kpd_bind

// kpd_is_diag_key_held() -> w0 = 1 if diag boot trigger key is pressed, else 0
FUNC_BEGIN kpd_is_diag_key_held
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADR_ABS x9, g_kpd_read_mask_fn
    ldr x10, [x9]
    cbz x10, 1f
    blr x10                          // w0 = active-high pressed key mask
    ADR_ABS x9, g_kpd_diag_key_bit
    ldr w1, [x9]
    tst w0, w1
    cset w0, ne
    b 2f
1:
    mov w0, #0
2:
    ldp x29, x30, [sp], #16
    ret
FUNC_END kpd_is_diag_key_held
