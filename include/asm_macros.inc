// include/asm_macros.inc — Shared AArch64 assembly macros for AINAOS (beta).
// Pure gas macros only. No platform constants.

.ifndef AINAOS_ASM_MACROS_INC
.equ AINAOS_ASM_MACROS_INC, 1

.macro LOAD32 reg, imm
    movz \reg, #((\imm) & 0xFFFF)
    movk \reg, #(((\imm) >> 16) & 0xFFFF), lsl #16
.endm

.macro LOAD64 reg, imm
    movz \reg, #((\imm) & 0xFFFF)
    movk \reg, #(((\imm) >> 16) & 0xFFFF), lsl #16
    movk \reg, #(((\imm) >> 32) & 0xFFFF), lsl #32
    movk \reg, #(((\imm) >> 48) & 0xFFFF), lsl #48
.endm

.macro ADR_ABS reg, sym
    adrp \reg, \sym
    add  \reg, \reg, :lo12:\sym
.endm

.macro FUNC_BEGIN name
    .align 4
    .global \name
    .type \name, @function
\name:
.endm

.macro FUNC_END name
    .size \name, . - \name
.endm

// Naturally aligned BSS globals (prevents SCTLR_EL1.A faults on hardware).
.macro BSS_U32 name
    .balign 4
    .global \name
    .type \name, @object
\name:
    .zero 4
    .size \name, 4
.endm

.macro BSS_U64 name
    .balign 8
    .global \name
    .type \name, @object
\name:
    .zero 8
    .size \name, 8
.endm

.macro BSS_ALIGNED name, bytes
    .balign 8
    .global \name
    .type \name, @object
\name:
    .zero \bytes
    .size \name, \bytes
.endm

.endif
