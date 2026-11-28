// boot/vectors.S — AArch64 exception & fault vector tables.
//
// Table 1 (.vectors): catch-all panic entries (default for EL1).
// Table 2 (.vectors2): sync/data/instr/undef handlers + panic filler.
//
// Total bytes per table: 16 entries x 128 = 2048 (0x800), aligned.
//
.section .vectors, "ax"
.align 11
.global __vectors_start
__vectors_start:
    .rept 16
    .balign 128
    b panic
    .endr

.section .vectors2, "ax"
.align 11
.global __vectors_start2
__vectors_start2:
    b fault_svc
    .balign 128
    b data_abort
    .balign 128
    b instruction_abort
    .balign 128
    b undefined_instr
    .balign 128
    .rept 12
    .balign 128
    b panic
    .endr
