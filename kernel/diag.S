// kernel/diag.S — Single runtime `diag` flag (NOT a forked build!).
// Build default comes from build/build_stamp.inc (AINAOS_DIAG_DEFAULT),
// optionally overridden to 1 at boot by a held key or boot parameter.
// Also provides the active on-screen build/image stamp string ("... demo" vs "... diag").

.include "include/asm_macros.inc"
.include "build/build_stamp.inc"

.section .bss
BSS_U32 g_diag_mode                  // 0 = demo, 1 = diag (runtime truth)

.section .rodata
.balign 4
stamp_demo_str:
    AINAOS_MODE_DEMO_STR
stamp_diag_str:
    AINAOS_MODE_DIAG_STR
stamp_utc_str:
    AINAOS_BUILD_UTC_STR

.section .text

// diag_init(w0 = runtime_override_flag) -> w0 = active g_diag_mode (0 or 1)
// Active mode = (AINAOS_DIAG_DEFAULT != 0) || (runtime_override_flag != 0).
FUNC_BEGIN diag_init
    mov w1, #AINAOS_DIAG_DEFAULT
    orr w1, w1, w0
    cmp w1, #0
    cset w0, ne
    ADR_ABS x9, g_diag_mode
    str w0, [x9]
    ret
FUNC_END diag_init

// diag_is_enabled() -> w0 = 0 (demo) or 1 (diag)
FUNC_BEGIN diag_is_enabled
    ADR_ABS x9, g_diag_mode
    ldr w0, [x9]
    ret
FUNC_END diag_is_enabled

// diag_stamp_str() -> x0 = NUL-terminated active stamp matching runtime mode
FUNC_BEGIN diag_stamp_str
    ADR_ABS x9, g_diag_mode
    ldr w10, [x9]
    cbnz w10, 1f
    ADR_ABS x0, stamp_demo_str
    ret
1:
    ADR_ABS x0, stamp_diag_str
    ret
FUNC_END diag_stamp_str

// diag_build_utc_str() -> x0 = NUL-terminated UTC build timestamp
FUNC_BEGIN diag_build_utc_str
    ADR_ABS x0, stamp_utc_str
    ret
FUNC_END diag_build_utc_str
