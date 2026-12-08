# Interactive shell (AINAOS)

Issue #26. Status: implemented and tested under QEMU; the default boot image
now runs the shell as task 1.

## Boot behaviour

1. UART is initialised and the boot banner is printed.
2. MMU/caches are enabled.
3. `uart_rx_init(33)` routes the PL011 RX interrupt (QEMU) and the shell is
   created as task 1.
4. `task_yield` hands the CPU to the shell; task 0 becomes the idle task.

`make qemu` reaches the `AINAOS>` prompt in well under a second (measured
~60–230 ms; the CI budget is 5 s).

## Task model

The shell is a normal kernel task. It blocks in `wfi` while the RX ring is
empty and is woken by the UART or timer interrupt. IRQs do not switch tasks
(issue #96), so the shell runs cooperatively.

In polled mode (RX IRQ not routed, e.g. MT6795) it busy-polls instead of
`wfi`, so bytes are not lost between timer ticks.

## Commands

| Command | Description |
|---|---|
| `help` | Command list |
| `echo <text>` | Print the argument |
| `history` | Numbered previous commands |
| `uptime` | Milliseconds since boot and 100 Hz ticks |
| `tasks` | Task table: id, state, SP, stack top, used bytes |
| `irq` | Total interrupts handled |
| `mem` | BSS start/end addresses |
| `peek <hex>` | Read a 64-bit word through the guarded accessor |
| `poke <hex> <hex>` | Write a 64-bit word through the guarded accessor |
| `debug [on\|off]` | Enable/disable `peek` and `poke` |
| `panic` | Take a synchronous fault (fault dump) |
| `reboot` | PSCI `SYSTEM_RESET` |
| `poweroff` | PSCI `SYSTEM_OFF` |

`peek`/`poke` go through `kernel/irq/fault.S`'s guarded load/store, so a bad
address returns a status instead of panicking. They are also gated behind the
runtime `debug` flag (on by default); `debug off` makes them print
`peek/poke disabled (debug off)`.

## Line editing and history

CR or LF ends a line. Backspace and DEL erase. Printable ASCII (0x20–0x7E) is
echoed; other control bytes are ignored. Lines are capped at 126 characters.
The last 8 commands are kept in a ring; the up/down arrows recall them, and
`history` prints the ring with 1-based numbering.

## Known limits

- On MT6795 the RX IRQ is not yet routed, so the shell uses the polled
  fallback. Wiring UART3's IRQ is the remaining #22 hardware step.
- `reboot`/`poweroff` rely on a PSCI implementation; a bare LK payload may
  ignore them (the shell prints "failed").
- IRQs do not preempt the shell; a long-running command is not interruptible.
