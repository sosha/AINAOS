// boot/vectors.S — AArch64 exception & fault vector tables.
//
// AArch64 vector table layout (each entry 128 bytes, offset = slot*128):
//
//   Slot  Offset   Source          Exception class       Typically used
//   0     0x000    Current EL SP0  Synchronous           fault_dispatch
//   1     0x080    Current EL SP0  IRQ                   irq_handler
//   2     0x100    Current EL SP0  FIQ                   panic
//   3     0x180    Current EL SP0  SError                panic
//   4     0x200    Current EL SPx  Synchronous           fault_dispatch   ← we run EL1 SPx
//   5     0x280    Current EL SPx  IRQ                   irq_handler      ← we run EL1 SPx
//   6     0x300    Current EL SPx  FIQ                   panic
//   7     0x380    Current EL SPx  SError                panic
//   8-15  0x400+   Lower EL (AArch64/AArch32)            panic
//
// Table 1 (.vectors): catch-all panic (16 entries).
// Table 2 (.vectors2): per-class handlers with panic filler (16 entries).
//
// Total bytes per table: 16 x 128 = 2048 (0x800).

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
    b panic                       // slot 0: sync (SP0)  → panic
    .balign 128
    b irq_handler                 // slot 1: IRQ   (SP0) → IRQ dispatcher
    .balign 128
    b panic                       // slot 2: FIQ   (SP0) → panic
    .balign 128
    b panic                       // slot 3: SError(SP0) → panic
    .balign 128
    b fault_dispatch              // slot 4: sync (SPx)  → fault decoder
    .balign 128
    b irq_handler                 // slot 5: IRQ   (SPx) → IRQ dispatcher
    .balign 128
    b panic                       // slot 6: FIQ   (SPx) → panic
    .balign 128
    b panic                       // slot 7: SError(SPx) → panic
    .balign 128
    .rept 8
    .balign 128
    b panic
    .endr