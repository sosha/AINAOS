# Fault decoding & stack dump (AINAOS)

Issue #21 [P2-02]. Status: implemented and tested under QEMU.

## What happens on a synchronous exception

Every synchronous vector slot (current EL SP0, current EL SPx, lower EL A64)
branches to `fault_entry` in `kernel/irq/fault.S`. The entry:

1. Captures `ESR_EL1`, `FAR_EL1`, `ELR_EL1`, `SPSR_EL1`, the faulting `SP`
   (`SP_EL1` for EL1h, `SP_EL0` for EL0/EL1t), `LR`, `FP`, and `x19`/`x20`
   into `fault_frame`.
2. Takes the nested-fault guard. If a fault is already being reported, it
   prints `FAULT: nested fault while reporting, halting` once and parks.
   It never recurses.
3. If the abort is a data abort from EL1 and a guarded `peek`/`poke` is
   active, it skips the faulting access, returns the recorded error code in
   `x0`, restores `SP`/`LR`/`FP`/`x19`/`x20`, and `eret`s back into the
   helper. No panic.
4. Otherwise it calls `fault_dispatch`: decode, registers, unwind, `panic`.

The old design had one entry per class and the vector table called
`fault_dispatch` directly. That never populated `fault_frame`, so the dump was
empty and the handler returned through a stale `x30`. The vector table now has
one synchronous entry, and the EC in ESR selects the message.

## Exception classes printed

| EC | Meaning |
|----|---------|
| `0x00` | undefined instruction |
| `0x07` | FP/SIMD trap |
| `0x0e` | illegal execution state |
| `0x11` | SVC (AArch32) |
| `0x15` | SVC (AArch64), prints `#imm16` |
| `0x18` | trapped MSR/MRS |
| `0x20` | instruction abort (lower EL) |
| `0x21` | instruction abort (same EL) |
| `0x22` | PC alignment fault |
| `0x24` | data abort (lower EL) |
| `0x25` | data abort (same EL) |
| `0x26` | SP alignment fault |
| `0x3c` | BRK breakpoint |

Data and instruction aborts also decode the fault status code (DFSC/IFSC):

| FSC | Meaning |
|-----|---------|
| `0b000000` | address size fault, level 0 |
| `0b0001xx` | translation fault, level `xx` |
| `0b0010xx` | access flag fault, level `xx` |
| `0b0011xx` | permission fault, level `xx` |
| `0b010000` | synchronous external abort |
| `0b0101xx` | external abort on translation table walk |
| `0b100001` | alignment fault |

Data aborts also print `read`/`write` from ISS.WnR. Example:

```
ESR 0x0000000096000047: data abort (same EL) write translation fault level 3
  FAR  0x0000008000000000  ELR  0x0000000040080248  SPSR 0x00000000800003C5
STACK:
  pc   fault_selftest_trigger+0xC
  #1  fault_selftest+0xA4
  #2  _start+0xF4
```

## Stack dump and symbols

`kernel/irq/unwind.S` prints the faulting PC (frame 0, always reliable) and
then walks the AAPCS64 frame chain:

```
stp x29, x30, [sp, #-16]!
mov x29, sp
[x29]     = caller's x29
[x29 + 8] = caller's return address
```

Each pointer is validated before use: 16-byte aligned, strictly increasing,
inside RAM. A bad chain stops the walk; the nested guard catches a fault in
the reporter itself.

Symbol names come from `kernel/irq/symbols.S`, which reads a table generated
at build time by `tools/gen_symtab.py`. The table is built from the linked
ELF's `STT_FUNC` symbols only, so local labels inside a function do not shadow
the function name. The build links twice: once without the table to learn the
text addresses, then again with it. The table lives in `.rodata`, after
`.text`, so no code address moves between passes.

`make build` generates the table; `build/symtab.<platform>.S` is disposable.

## Guarded peek / poke

```
peek(x1 = address)          -> x0 = value, or 0 on fault
poke(x1 = address, x2 = value) -> x0 = 0 on success, 1 on fault
```

Both set `g_peek_poke_active` around the access. On a data abort the entry
handler records `g_fault_status = 1`, loads `g_peek_poke_fault_ret` into
`x0`, advances `ELR_EL1` by 4, and returns. `poke` must not overwrite `x0`
after the store, or the fault code is lost; it sets `x0 = 0` before the store
and leaves it alone.

## Self-test

`make faultelf` builds the payload with `-DFAULT_SELFTEST`. At boot, after the
MMU is on, `boot/start.S`:

1. decodes eight synthetic ESRs (translation, permission, alignment, address
   size, access flag, instruction abort, SVC, undefined),
2. does a guarded read and write outside the 39-bit VA (both must recover),
3. takes one real data abort from `fault_selftest_trigger` so the full dump
   runs.

`tests/unit/test_fault.sh` runs it under QEMU and checks every message, the
guarded return codes, the symbolised PC, the caller frame, and that the nested
guard did not fire. It is part of `make test`.

## Deferred

A fault taken from EL0 still panics. There is no user task or address space
yet; the vector slot and the `SP_EL0` capture are in place, but isolation
(kill the task, keep the kernel) belongs to #57 and #51.
