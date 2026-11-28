# Fault decoding & stack dump (AINAOS)

## Overview

This document describes how AINAOS handles fault detection, decoding, and debugging in the kernel. The goal is to make kernel faults actionable by providing:

1. **Clear fault class identification** via ESR_EL1 exception class (EC) decoding
2. **Stack trace** showing the call chain at the point of failure
3. **Guarded memory access** (peek/poke) that reports errors instead of panicking

## ESR_EC Table

| EC value | Exception class (AArch64) | Description |
|----------|---------------------------|-------------|
| 0x00     | Unknown / Undefined       | Invalid instruction or undefined behavior |
| 0x01     | Reset                     | Reset exception (not implemented in AINAOS) |
| 0x02     | Synchronicity             | Synchronous exception (e.g., unused instruction) |
| 0x03     | Prefetch Abort            | Prefetch abort (not implemented) |
| 0x04     | Data Abort (current EL)   | Data access violation in the current exception level |
| 0x05     | Data Abort (other EL)     | Data access violation in another exception level |
| 0x05     | Instruction Abort (current EL) | Invalid instruction fetch in current EL |
| 0x06     | Instruction Abort (other EL) | Invalid instruction fetch in another EL |
| 0x07     | Software Interrupt (SVC)  | Supervisor call (SVC) |
| 0x08     | Hypervisor Call (HVC)     | Hypervisor call (HVC) |
| 0x09     | Privileged Monitor Call (PMC) | PMC call |
| 0x0A     | Hypervisor Timer Exit     | Timer exit from hypervisor |
| 0x0B     | Hypervisor Call (IPI)     | Inter-processor interrupt |
| 0x0C     | Not Used                  | Reserved |
| 0x0D     | Not Used                  | Reserved |
| 0x0E     | Not Used                  | Reserved |
| 0x0F     | Not Used                  | Reserved |
| 0x10     | Not Used                  | Reserved |
| 0x11     | Not Used                  | Reserved |
| 0x12     | Not Used                  | Reserved |
| 0x13     | Not Used                  | Reserved |
| 0x14     | Not Used                  | Reserved |
| 0x15     | SVC (AArch64)             | Supervisor call (SVC) |
| 0x16     | Not Used                  | Reserved |
| 0x17     | Not Used                  | Reserved |
| 0x18     | Not Used                  | Reserved |
| 0x19     | Not Used                  | Reserved |
| 0x1A     | Not Used                  | Reserved |
| 0x1B     | Not Used                  | Reserved |
| 0x1B     | Not Used                  | Reserved |
| 0x1C     | Not Used                  | Reserved |
| 0x1D     | Not Used                  | Reserved |
| 0x1E     | Not Used                  | Reserved |
| 0x1F     | Not Used                  | Reserved |
| 0x20     | Instruction Abort (current EL) | Invalid instruction fetch in current EL |
| 0x21     | Instruction Abort (other EL) | Invalid instruction fetch in another EL |
| 0x22     | Not Used                  | Reserved |
| 0x23     | Not Used                  | Reserved |
| 0x24     | Data Abort (current EL)   | Data access violation in current EL |
| 0x25     | Data Abort (other EL)     | Data access violation in another EL |
| 0x26     | Not Used                  | Reserved |
| 0x27     | Not Used                  | Reserved |
| 0x28     | Not Used                  | Reserved |
| 0x29     | Not Used                  | Reserved |
| 0x2A     | Not Used                  | Reserved |
| 0x2B     | Not Used                  | Reserved |
| 0x2C     | Not Used                  | Reserved |
| 0x2D     | Not Used                  | Reserved |
| 0x2E     | Not Used                  | Reserved |
| 0x2F     | Not Used                  | Reserved |
| 0x30     | Not Used                  | Reserved |
| 0x31     | Not Used                  | Reserved |
| 0x32     | Not Used                  | Reserved |
| 0x33     | Not Used                  | Reserved |
| 0x34     | Not Used                  | Reserved |
| 0x35     | Not Used                  | Reserved |
| 0x36     | Not Used                  | Reserved |
| 0x37     | Not Used                  | Reserved |
| 0x38     | Not Used                  | Reserved |
| 0x39     | Not Used                  | Reserved |
| 0x3A     | Not Used                  | Reserved |
| 0x3B     | Not Used                  | Reserved |
| 0x3B     | Not Used                  | Reserved |
| 0x3C     | Not Used                  | Reserved |
| 0x3D     | Not Used                  | Reserved |
| 0x3E     | Not Used                  | Reserved |
| 0x3F     | Not Used                  | Reserved |

*Only a subset of these values are currently implemented in AINAOS:*

- **0x15 (SVC)** → `dispatch_svc` - system call entry
- **0x24 (Data Abort)** → `dispatch_data_abort` - data access fault
- **0x20 (Instruction Abort)** → `dispatch_instr_abort` - invalid instruction fetch
- **0x00 (Unknown/Undefined)** → `dispatch_undef` - undefined instruction or invalid EC

## Fault_dispatch Flow

1. **Save fault frame** - `fault_svc`, `data_abort`, `instruction_abort`, `undefined_instr` each save ESR, FAR, ELR, SPSR, SP, LR, FP into `fault_frame`.
2. **Decode ESR_EL1** - Extract EC (bits 31:26) from ESR_EL1.
3. **Route by EC** - Each EC value maps to a handler:
   - `dispatch_svc` - prints "FAULT: SVC (syscall)" via UART
   - `dispatch_data_abort` - prints "FAULT: Data Abort, FAR = 0x" + FAR value
   - `dispatch_instr_abort` - prints "FAULT: Instruction Abort"
   - `dispatch_undef` - prints "FAULT: Undefined Instruction"
   - Unknown EC → generic "FAULT: unknown EC = 0x" message
4. **Stack unwind** - `bl unwind` walks the frame pointer chain from the saved `fp` field in `fault_frame` and prints each frame's LR (return address) via UART.
5. **Recovery path** - For data aborts occurring inside guarded `peek`/`poke` accesses, the handler:
   - Records the fault via `g_fault_status = 1`
   - Loads the fault return code (`g_peek_poke_fault_ret`)
   - Clears the active flag (`g_peek_poke_active = 0`)
   - Advances `elr_el1` by 4 bytes (skips the faulting instruction)
   - Executes `eret` to return to the caller with the fault status in `x0`

## Guarded peek/poke API

The kernel provides two simple functions for safe memory access:

### `peek(address)`
- **Purpose**: Read 8 bytes from `address`
- **Return**: Value on success, 0 on fault
- **Fault handling**: If the access causes a data abort, the handler:
  - Sets `g_fault_status = 1`
  - Loads `g_peek_poke_fault_ret = 0` (error code)
  - Advances `elr_el1` past the faulting instruction
  - Executes `eret` to return to the caller

### `poke(address, value)`
- **Purpose**: Write 8 bytes to `address`
- **Return**: 0 on success, 1 on fault
- **Fault handling**: If the access causes a data abort, the handler:
  - Sets `g_fault_status = 1`
  - Loads `g_peek_poke_fault_ret = 1` (error code)
  - Clears the active flag (`g_peek_poke_active = 0`)
  - Advances `elr_el1` past the faulting instruction
  - Executes `eret` to return to the caller with error status in `x0`

Both functions use the same fault recovery mechanism as data abort handlers, so they never cause a kernel panic.

## Integration points

- **Vector table** (`boot/vectors.S`) contains two sections:
  - `.vectors` (16 entries) - default panic handler for all exceptions
  - `.vectors2` (64 entries) - per-class handlers (`fault_svc`, `data_abort`, `instruction_abort`, `undefined_instr`) plus 12 padding entries
- **Fault frame** (`kernel/irq/fault.S`) stores all relevant register state for decoding and unwinding.
- **Unwind** (`kernel/irq/unwind.S`) walks the frame pointer chain and prints each frame's LR via UART.
- **Main boot flow** (`boot/start.S`) enables the vector table via `vbar_el1`, initializes UART, then proceeds to panic test.

## Acceptance Criteria

- Each common fault class produces a clear, correct message.
- Stack dump shows the call chain leading to the fault.
- No infinite recursion on nested faults.
- Guarded peek/poke operations report errors instead of crashing the kernel.
- QEMU smoke test demonstrates the full flow with UART output.

## References

- `boot/vectors.S` - vector table definition
- `kernel/irq/fault.S` - fault handlers and recovery logic
- `kernel/irq/unwind.S` - frame-pointer stack unwinder
- `Makefile` - build targets including `make qemu` for smoke testing