# UART driver and receive path (AINAOS)

Issues #22 (UART RX interrupt), #26 (shell) and #111 (MT6795 routing).
Status: implemented and tested under QEMU (interrupt path) and via the polled
fallback; the MT6795 INTID-123 route is in code, on-device verification pending.

The same driver serves two register layouts, selected at `uart_set_base()` time:

| Platform | Base | Layout | Console |
|---|---|---|---|
| QEMU `virt` | `0x09000000` | PL011 | `-nographic` |
| MT6795 | `0x11002000` (UART0) / `0x11005000` (UART3) | 8250/16550-compatible | `ttyMT3,921600n1` |

## PL011 registers used

| Offset | Register | Use |
|---|---|---|
| `0x00` | `UARTDR` | TX write / RX read (read clears the RX interrupt) |
| `0x18` | `UARTFR` | bit 4 `RXFE` (RX FIFO empty), bit 5 `TXFE`, bit 7 `TXFF` |
| `0x2C` | `UARTLCR_H` | line control (`0x70` = 8 bits, FIFO enabled) |
| `0x30` | `UARTCR` | control (`0x301` = UARTEN, TXE, RXE) |
| `0x38` | `UARTIMSC` | interrupt mask (bit 4 `RXIM`) |
| `0x44` | `UARTICR` | interrupt clear (bit 4 `RXIC`) |

The PL011 RX interrupt is GIC **SPI 1 → INTID 33** on QEMU `virt`.

## Boot-time type-ahead (issue #100)

`uart_init` sets `UARTCR = 0x301` (`UARTEN | TXE | RXE`) and
`UARTLCR_H = 0x70` (8-bit, FIFO) immediately, so bytes typed or piped while the
machine is still booting land in the RX FIFO instead of being discarded. Later,
`uart_rx_init` must not write `UARTCR = 0` to reconfigure: disabling the UART
flushes the FIFO and drops that type-ahead. It instead ORs the enable bits in
place, unmasks `RXIM`, and then drains the FIFO into the software ring with
`uart_rx_irq`, so buffered bytes reach the shell even if the interrupt does not
re-assert for data that arrived before it was enabled.

## 16550 registers used (MT6795)

| Offset | Register | Use |
|---|---|---|
| `0x00` | `THR` / `RBR` | TX / RX byte |
| `0x04` | `IER` | bit 0 "received data available" |
| `0x08` | `FCR` | FIFO enable + clear |
| `0x0C` | `LCR` | line control (DLAB, 8N1) |
| `0x10` | `MCR` | bit 3 `OUT2` (asserted so RX interrupts reach the GIC) |
| `0x14` | `LSR` | bit 0 `DR` (data ready), bit 5 `THRE` |

MT6795 boot uses UART0 (`0x11002000`). Its RX IRQ is **INTID 123**: the stock
DTB node `AP_UART0@0x11002000` lists `interrupts = <0x00 0x5b 0x08>`
(SPI 91 + 32). `board_irq_init` (`platform/mt6795/platform_init.S`)
publishes 123 to `g_board_uart_intid`; `boot/start.S` passes it to
`uart_rx_init`, which sets
`MCR.OUT2`, enables IER data-available, drains any pre-route bytes into the
ring, and routes the IRQ via `gic_route` (priority + `ITARGETSR` CPU0 +
enable). On-device delivery is not yet verified; `uart_rx_init(0)` (polled
fallback) is now only used by the `SHELL_POLLED` test image.

## Receive ring

A single-producer / single-consumer ring decouples the IRQ handler from the
shell:

- 256-byte buffer, 8-bit head/tail indices (masked to `0xff`).
- Producer (`uart_rx_irq`, in IRQ context) drains the hardware FIFO and advances
  the tail after a `dmb ish`.
- Consumer (`uart_getc_nb`, in task context) reads the byte before advancing the
  head after a `dmb ish`.
- A full ring drops new bytes rather than blocking the IRQ handler.

## Polled fallback

When the RX interrupt is not routed (`g_uart_irq == 0`, the `SHELL_POLLED`
image), `uart_getc_nb` polls the hardware FIFO directly (`UARTFR.RXFE` for
PL011, `LSR.DR` for the 16550) and returns `-1` when empty. The shell
busy-polls in this mode instead of `wfi`, so no input is lost between timer
ticks. With an IRQ routed, the ring is authoritative (the handler drains the
FIFO), so an empty ring reports empty.

## MT6795 register details (kernel cross-check, 2026-12-14)

From `platform_uart.h` in the LineageOS kernel tree (see
`lineage-kernel.md`): 16550-style registers at 32-bit stride
(THR/RBR `+0x00`, IER `+0x04`, IIR/FCR `+0x08`, LCR `+0x0C`, MCR `+0x10`,
LSR `+0x14`, MSR `+0x18`, DLL/DLH under DLAB, EFR under LCR=0xBF),
input clock **26 MHz** (`UART_SYSCLK = MTK_SYSCLK_26`). MTK extensions:
`UART_HIGHSPEED+0x24` (high-speed mode select for exact high baud
rates), `UART_FRACDIV_L+0x54` / `UART_FRACDIV_M+0x58` (fractional
divisor — the precision path for 921600 baud, cf. #80),
`UART_RXTRI_AD+0x50`, `UART_SLEEP_EN+0x48`, `UART_DMA_EN+0x4C`,
`UART_ACTIVE_EN+0x60`, `UART_RX_SEL+0x90` (USB-PHY UART switch side).
Board console is UART3 (`0x11005000`, SPI 94); UART0 is the USB-debug
port — see `lineage-kernel.md` §1.

## API

| Function | Signature | Description |
|---|---|---|
| `uart_set_base` | `(x0=base)` | Select the layout from the base address |
| `uart_init` | `(x0=base, x1=divisor)` | Configure the line and enable RX (`UARTCR = 0x301`) |
| `uart_rx_init` | `(x0=irq)` | Unmask the RX IRQ, drain buffered RX, route the IRQ (`0` disables IRQ RX) |
| `uart_rx_irq` | `()` | Drain the RX FIFO into the ring (IRQ handler) |
| `uart_getc_nb` | `() -> w0` | Next byte, or `-1` when empty |
| `uart_putc` | `(w1=char)` | Blocking TX byte |
| `uart_puts` | `(x0=str)` | Blocking NUL-terminated string |
| `uart_puthex` | `(x0=value)` | 16 hex digits |
| `uart_putdec` | `(x0=value)` | Unsigned decimal |

## IRQ dispatch

`kernel/irq/irq.S` acknowledges the interrupt, increments `g_irq_counter`, then
dispatches:

- **INTID `g_board_timer_ppi`** (30, board table) → re-arm the timer,
  `timer_tick`, `sched_wake`.
- **INTID `g_uart_irq`** (33 on QEMU, 123 on MT6795) → `uart_rx_irq`.
- IDs 1020–1023 (spurious, #111) → ignored: no counter increment, no EOIR.
- Anything else → counted and EOI'd.

## Tests

- `tests/unit/test_shell.sh` — interrupt path: prompt, help, echo, history,
  up-arrow recall, uptime, tasks, mem, peek, the debug gate, unknown command,
  panic.
- `tests/unit/test_shell_polled.sh` — polled fallback (`make shellpoll`).
- `tests/unit/test_boot_prompt.sh` — prompt within the 5 s budget (#27).
- `tests/unit/test_boot_typeahead.sh` — a line piped in during boot is executed
  intact (`zz` and `help`), i.e. no boot-time type-ahead loss (#100).
- `tests/unit/test_irq_spurious.sh` — unknown/spurious IRQ (`make irqself`).
