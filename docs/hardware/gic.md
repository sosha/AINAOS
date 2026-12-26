# GIC-400 driver (AINAOS)

## Memory map

| Register block | MT6795 base | QEMU virt base | Size |
|---|---|---|---|
| GICD (distributor) | `0x10221000` | `0x08000000` | 0x1000 |
| GICC (CPU interface) | `0x10222000` | `0x08010000` | 0x1000 |

Swap the bases in `boot/start.S` when moving between QEMU and hardware:
```asm
mov x0, #0x08000000    // GICD  (QEMU)
mov x1, #0x08010000    // GICC  (QEMU)
// MT6795: 0x10221000 / 0x10222000
bl gic_set_base
bl gic_init
```

## GICD (Distributor) registers

| Offset | Name | Width | Purpose |
|---|---|---|---|
| `0x000` | `CTLR` | 32 | Control: bit0 EnableGrp0, bit1 EnableGrp1 |
| `0x004` | `TYPER` | 32 | Type (max # of interrupts, security ext) |
| `0x008` | `IIDR` | 32 | Implementer ID |
| `0x080` | `IGROUPn` | 32 | Interrupt group (secure/non-secure), 32 per reg |
| `0x100` | `ISENABLEn` | 32 | Set enable, 32 per reg |
| `0x180` | `ICENABLEn` | 32 | Clear enable, 32 per reg |
| `0x200` | `ISPENDRn` | 32 | Set pending, 32 per reg |
| `0x280` | `ICPENDRn` | 32 | Clear pending, 32 per reg |
| `0x300` | `ISACTIVERn` | 32 | Set active, 32 per reg |
| `0x380` | `ICACTIVERn` | 32 | Clear active, 32 per reg |
| `0x400` | `IPRIORITYn` | 32 | Priority, 4 IRQs per reg (8 bits each) |
| `0x800` | `ITARGETSRn` | 32 | Target CPU, 4 IRQs per reg |
| `0xC00` | `ICFGRn` | 32 | Configuration (edge/level), 16 IRQs per reg |

## GICC (CPU interface) registers

| Offset | Name | Width | Purpose |
|---|---|---|---|
| `0x000` | `CTLR` | 32 | Control: bit0 Enable |
| `0x004` | `PMR` | 8 | Priority mask (0xFF allows all) |
| `0x008` | `BPR` | 32 | Binary point (group vs subpriority split) |
| `0x00C` | `IAR` | 32 | Interrupt acknowledge (returns IRQ ID) |
| `0x010` | `EOIR` | 32 | End of interrupt (write IRQ ID) |
| `0x014` | `RPR` | 32 | Running priority |
| `0x018` | `HPPIR` | 32 | Highest priority pending interrupt |

## Driver API

| Function | Signature | Description |
|---|---|---|
| `gic_set_base` | `(x0=gicd_base, x1=gicc_base)` | Store base addresses |
| `gic_init` | `()` | Disable, clear enables/pending, enable GICD+GICC, set PMR=0xFF |
| `gic_enable_irq` | `(x0=irq)` | Set enable bit for IRQ |
| `gic_disable_irq` | `(x0=irq)` | Clear enable bit for IRQ |
| `gic_set_priority` | `(x0=irq, x1=priority)` | Set 8-bit priority (0-255) |
| `gic_ack` | `() -> x0` | Read IAR, return IRQ ID |
| `gic_eoi` | `(x0=irq)` | Write EOIR |
| `gic_route` | `(x0=irq, x1=priority)` | Convenience: set priority + enable |
| `gic_trigger_sgi` | `(x0=sgi)` | Raise a software interrupt on CPU0 (self-test) |

## IRQ handler flow

```
vector slot 5 (IRQ, SPx)
  └─ irq_handler
       ├─ gic_ack()          → x0 = IRQ ID
       ├─ increment g_irq_counter
       ├─ if ID == 30 (timer PPI):
       │     timer_rearm()    → program next CNTP_CVAL
       │     timer_tick()     → g_tick_counter++
       │     sched_wake()     → SLEEPING → READY when a deadline passed
       ├─ else if ID == g_uart_irq (33 on QEMU):
       │     uart_rx_irq()    → drain the RX FIFO into the ring
       ├─ else: (spurious/unknown)
       │     count it and fall through — never loops, never panics
       ├─ gic_eoi(x0)         → write EOIR
       └─ eret                → back to the interrupted instruction
```

Spurious IDs 1020–1023 are ignored (no counter, no EOIR, #111). Other
unhandled IDs are acknowledged, counted and EOId without special handling, so
an unexpected interrupt cannot lock up the kernel.
`tests/unit/test_irq_spurious.sh` raises SGI 0 (which the dispatcher does not
handle) and verifies exactly one interrupt is delivered and EOId. All GICD/GICC
MMIO accesses in `hal/gic_hal.S` are 32-bit; SPI routing goes through
`gic_set_target` (`ITARGETSRn` CPU0) inside `gic_route`.

The handler does not switch tasks (issue #96); see `docs/hardware/scheduler.md`
and `docs/hardware/timer.md`.

## Routing plan

- **Timer PPI 30**: implemented — `timer_init` programs `CNTP_CVAL_EL0` /
  `CNTP_CTL_EL0` and calls `gic_route(g_board_timer_ppi, 0x40)`
  (30 published by `board_irq_init`).
- **UART RX**: implemented — `uart_rx_init` configures the PL011/16550 receive
  interrupt and calls `gic_route(irq, 0x40)` (board table via
  `board_irq_init`: QEMU SPI 1 → INTID 33; MT6795
  UART0 SPI 91 → INTID 123 from the stock DTB `AP_UART0` node, hardware
  verification pending).
- **IRQ counter**: `g_irq_counter` is incremented on every IRQ; the `irq`
  shell command reads it.

## References

- `docs/archive/PLAN-2026-11-28.md` §2.5 (MMIO map), §4 Phase 2 (GIC task)
- `hal/gic_hal.S` — implementation
- `kernel/irq/irq.S` — IRQ dispatcher
- `boot/vectors.S` — vector table (slot 5 = IRQ, SPx)
- `boot/start.S` — GIC init call