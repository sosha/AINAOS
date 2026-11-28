// kernel/irq/unwind.S — Frame-pointer based stack unwinder for fault dumps.
//
// The unwinder walks the stack using the frame pointer (x29) and
// returns a NULL-terminated array of function names (symbols) in a
// static buffer.  It's used by fault_dispatch to show which function
// was executing when the fault occurred.
//
// The unwinder assumes:
//   - x29 (fp) points to the current stack frame
//   - each frame has a saved x29 (previous fp) at [fp, #-16]
//   - function symbols are available via DWARF DWARF_LINE_INFO
//   - we stop when we reach the entry point of the current EL or
//     when we hit a known sentinel value.
//
// This is a simplified version that works with the current
// assembly conventions (frame pointer chain, no frame pointer
// adjustments in leaf functions).