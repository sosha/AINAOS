// boot/vectors.S — AArch64 exception vector table
//
// Placed immediately after .text by boot/linker.ld at __vectors_start.
// All 16 vector slots branch to panic. The exception level (EL1 vs EL2)
// is detected in boot/start.S which sets VBAR_EL1/EL2 accordingly.

.section .vectors, "ax"
.align 11
.global __vectors_start
__vectors_start:
    .rept 16
    .balign 128
    b panic
    .endr
