// boot/vectors.S — AArch64 exception & fault vector tables.
//
// AArch64 vector table layout (each entry 128 bytes, offset = slot*128):
//
//   Slot  Offset   Source          Exception class       Handler
//   0     0x000    Current EL SP0  Synchronous           fault_entry
//   1     0x080    Current EL SP0  IRQ                   irq_handler
//   2     0x100    Current EL SP0  FIQ                   panic_fiq   (P06)
//   3     0x180    Current EL SP0  SError                panic_serror (P07)
//   4     0x200    Current EL SPx  Synchronous           fault_entry   ← EL1 SPx
//   5     0x280    Current EL SPx  IRQ                   irq_handler
//   6     0x300    Current EL SPx  FIQ                   panic_fiq   (P06)
//   7     0x380    Current EL SPx  SError                panic_serror (P07)
//   8     0x400    Lower EL A64    Synchronous           el0_sync_entry
//   9     0x480    Lower EL A64    IRQ                   irq_handler
//   10    0x500    Lower EL A64    FIQ                   panic_fiq   (P06)
//   11    0x580    Lower EL A64    SError                panic_serror (P07)
//   12    0x600    Lower EL A32    Synchronous           panic_serror (P07)
//   13-15 0x680+   Lower EL A32    IRQ/FIQ/SError        panic_serror (P07)
//
// FIQ/SError/A32 entries enter coded panic trampolines (#18): the blink
// code identifies the class even when UART/display are dead.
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
    b panic_serror                    // coded panic (P07) for every slot
    .endr

.section .vectors2, "ax"
.align 11
.global __vectors_start2
__vectors_start2:
    b fault_entry                 // slot 0: sync (SP0)
    .balign 128
    b irq_handler                 // slot 1: IRQ   (SP0)
    .balign 128
    b panic_fiq                   // slot 2: FIQ   (SP0) -> coded panic P06
    .balign 128
    b panic_serror                // slot 3: SError(SP0) -> coded panic P07
    .balign 128
    b fault_entry                 // slot 4: sync (SPx)  → fault decoder
    .balign 128
    b irq_handler                 // slot 5: IRQ   (SPx)
    .balign 128
    b panic_fiq                   // slot 6: FIQ   (SPx) -> coded panic P06
    .balign 128
    b panic_serror                // slot 7: SError(SPx) -> coded panic P07
    .balign 128
    b el0_sync_entry              // slot 8: sync (lower EL A64)
    .balign 128
    b irq_handler                 // slot 9: IRQ  (lower EL A64)
    .balign 128
    b panic_fiq                   // slot 10: FIQ (lower EL A64) -> P06
    .rept 5
    .balign 128
    b panic_serror                // slot 11: SError; slots 12-15: A32 group -> P07
    .endr
