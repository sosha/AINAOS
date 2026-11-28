// boot/vectors.S — AArch64 exception & fault vector table
//
// Two tables (both 128-byte aligned entries):
//   1. First 16 slots: panic (catch-all default).
//   2. Next 16 slots: dedicated sync/exception handlers:
//        - fault_svc      (Signal Control)
//        - data_abort     (Data Access Violation)
//        - instruction_abort (Illegal Instruction)
//        - undefined_instr (Undefined Opcode)
//
// After setting up the fault frame (ESR/FAR/ELR/SPSR) each slot calls
// `fault_dispatch` which reads the saved frame and routes to the proper
// handler. The vector table lives at 0x40080000 + 0x800 (VBAR_EL1).
//
.section .vectors, "ax"
.align 11
.global __vectors_start
__vectors_start:
    .rept 16
    .balign 128
    b panic
    .endr
    
    .rept 16
    .balign 128
    b fault_svc
    .endr
    
    .rept 16
    .balign 128
    b data_abort
    .endr
    
    .rept 16
    .balign 128
    b instruction_abort
    .endr
    
    .rept 16
    .balign 128
    b undefined_instr
    .endr
