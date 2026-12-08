// boot/vectors.S — AArch64 exception & fault vector tables.
//
// AArch64 vector table layout (each entry 128 bytes, offset = slot*128):
//
//   Slot  Offset   Source          Exception class       Handler
//   0     0x000    Current EL SP0  Synchronous           fault_entry
//   1     0x080    Current EL SP0  IRQ                   irq_handler
//   2     0x100    Current EL SP0  FIQ                   panic
//   3     0x180    Current EL SP0  SError                panic
//   4     0x200    Current EL SPx  Synchronous           fault_entry   ← EL1 SPx
//   5     0x280    Current EL SPx  IRQ                   irq_handler
//   6     0x300    Current EL SPx  FIQ                   panic
//   7     0x380    Current EL SPx  SError                panic
//   8     0x400    Lower EL A64    Synchronous           el0_sync_entry
//   9     0x480    Lower EL A64    IRQ                   irq_handler
//   10    0x500    Lower EL A64    FIQ                   panic
//   11    0x580    Lower EL A64    SError                panic
//   12    0x600    Lower EL A32    Synchronous           panic
//   13-15 0x680+   Lower EL A32    IRQ/FIQ/SError        panic
//
// fault_entry reads ESR_EL1 and selects the message, so the vector table no
// longer needs one entry per fault class. A synchronous exception always
// reaches a handler that saves fault_frame first.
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
    b fault_entry                 // slot 0: sync (SP0)
    .balign 128
    b irq_handler                 // slot 1: IRQ   (SP0)
    .balign 128
    b panic                       // slot 2: FIQ   (SP0)
    .balign 128
    b panic                       // slot 3: SError(SP0)
    .balign 128
    b fault_entry                 // slot 4: sync (SPx)  → fault decoder
    .balign 128
    b irq_handler                 // slot 5: IRQ   (SPx)
    .balign 128
    b panic                       // slot 6: FIQ   (SPx)
    .balign 128
    b panic                       // slot 7: SError(SPx)
    .balign 128
    b el0_sync_entry              // slot 8: sync (lower EL A64)
    .balign 128
    b irq_handler                 // slot 9: IRQ  (lower EL A64)
    .rept 6
    .balign 128
    b panic
    .endr
