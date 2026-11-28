// kernel/irq/fault.S — Stub fault handlers backing the extended vector table.
//
// Each handler is currently a thin stub that forwards to `panic`; real
// handling (ESR/FAR/ELR/SPSR save + `fault_dispatch` routing) lands in a
// later commit. For now these must resolve so the build is green.

.global fault_svc
.type fault_svc, @function
fault_svc:
    b panic

.global data_abort
.type data_abort, @function
data_abort:
    b panic

.global instruction_abort
.type instruction_abort, @function
instruction_abort:
    b panic

.global undefined_instr
.type undefined_instr, @function
undefined_instr:
    b panic
