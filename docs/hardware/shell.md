# Interactive shell (AINAOS)

Issue #26. Status: implemented and tested under QEMU. The EL1 kernel shell
runs as task 1 in the `kernshell` (and polled `shellpoll`) images; the
default boot image now runs PID 1 init + the EL0 shell service (`user/sh`,
#53 — see the EL0 section below).

## Boot behaviour

1. UART is initialised and the boot banner is printed.
2. MMU/caches are enabled.
3. `board_irq_init` publishes the board UART INTID (33 on QEMU PL011;
   123 on MT6795 from the stock DTB `AP_UART0` SPI 91 + 32 — see
   `docs/PORTING.md`) and `uart_rx_init` routes it; the shell is created
   as task 1. (`SHELL_POLLED` passes `0` = disabled instead.)
4. `task_yield` hands the CPU to the shell; task 0 becomes the idle task.

`make qemu` (default boot: init + EL0 shell) reaches the `sh>` prompt in
well under a second (measured ~117 ms; the CI budget is 5 s,
`tests/unit/test_boot_prompt.sh`). The `kernshell` image reaches the
`AINAOS>` prompt similarly.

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
| `reboot` | PSCI `SYSTEM_RESET` (or TOPRGU watchdog reset with `reboot --fallback`) |
| `poweroff` | PSCI `SYSTEM_OFF` (TOPRGU reset fallback with `poweroff --fallback`) |
| `clock` | Wall clock (#49): show local time |
| `clock set HH:MM:SS` | Set local time (rebases uptime-derived time, tz re-applied on display) |
| `clock tz <+/-minutes>` | Set timezone offset in minutes (clamped to ±840) |
| `clock alarm HH:MM` | Arm a daily alarm (checked at every command dispatch) |
| `clock alarm off` | Disarm the alarm |
| `pwrkey` | PMIC power-button status (down/blank); one poll pass |
| `pwrkey inject` / `pwrkey release` | QEMU test fakes for the PMIC edge/debounce state |
| `cap <id>` | Invoke a registered capability (#142: STUB entries are denied `-EPERM`, counted in `g_cap_denied`, expdb-logged) |
| `aimem` | AI memory service (#142): print service pid |
| `aimem <key>` | Query the aimem service for a key |
| `aimem <key> <value>` | Store a key/value pair in the aimem service |
| `usbtest` | MUSB EP0 + bulk + IRQ + PHY/slew + BC1.2 + DMA + CDC bridge selftests vs fake regs (test builds, #58) |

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

- On MT6795 boot now routes the UART0 RX IRQ (INTID 123); the `SHELL_POLLED`
  image still exercises the polled fallback. On-device IRQ delivery is pending
  verification (#111) — if INTID 123 does not fire on silicon, force
  `make shellpoll` behaviour on hardware until the routing is rechecked.
- `reboot`/`poweroff` rely on a PSCI implementation; a bare LK payload may
  ignore them (the shell prints "PSCI refused" and falls back). The
  conduit is selected at build time like everywhere else (SMC on MT6795 — stock DTB
  `method = "smc"`; HVC under QEMU): `kernel/shell/shell.S`
  do_reboot/do_poweroff, `kernel/syscall.S` SYS_REBOOT/SYS_POWEROFF,
  `kernel/smp/smp.S` CPU_ON (#48). If the PSCI call returns (refused),
  the EL1 shell path and the SYS_REBOOT/SYS_POWEROFF path fall back to
  `platform_reset_fallback()` in `hal/reset_hal.S`, which programs
  MediaTek TOPRGU (0x10007000: MODE = key|ENABLE|AUTO_RESTART,
  LENGTH=1, RESTART=0x1971, SWRST=0x1209) and requests a reset.
  The PMIC reset/power-off register map is still not in-tree (tracked
  under #48/#137). `reboot --fallback` / `poweroff --fallback` force
  the fallback path without trying PSCI. QEMU coverage:
  `tests/unit/test_el1reboot.sh` (EL1 shell),
  `test_initreboot.sh` (EL0 → IPC → PID 1 → syscall),
  `tests/unit/test_reset.sh` (forced fallback + fake TOPRGU writes).
- IRQs do not preempt the shell; a long-running command is not interruptible.
- The wall clock (#49) has no RTC source in-tree (the PMIC register map is
  still unknown, #47/#48), so time-of-day is derived from
  `timer_uptime_ns` plus the base set by `clock set`; before any `set` it
  shows uptime-since-boot in UTC. Settings (base, tz, alarm) are in-memory
  only — they do not persist across reboot until an RTC or AINA-FS-backed
  store exists. The alarm is checked at every shell command dispatch
  (including an empty line) and prints `ALARM HH:MM` once on crossing;
  `clock` output is mirrored to the framebuffer console ring
  (`fb_console_putc`). QEMU coverage: `tests/unit/test_clock.sh`.

## EL0 shell (`user/sh`, #53)

`user/sh/sh.S` is a minimal shell running entirely at EL0 on syscalls
(blocking `SYS_READ` byte-at-a-time, `SYS_WRITE`, `SYS_TIME`, `SYS_GETPID`,
`SYS_EXIT`, `SYS_IPC_SEND` for shutdown requests); it has no access to kernel
memory by construction. init
execs its embedded image for service-table entries named `sh`
(`user/init/sh_blob.S`); when the shell runs `exit`, init reaps it and
advances/respawns like any supervised service (`tests/unit/test_el0sh.sh`
drives two `service sh` entries over serial to `INIT: PASS`).

| Command | Description |
|---|---|
| `help` | Command list |
| `echo <text>` | Print the argument |
| `uptime` | Milliseconds since boot (`SYS_TIME`) |
| `pid` | The shell's own EL0 pid (`SYS_GETPID`) |
| `exit` | Exit 0; init reaps and advances to the next service |
| `reboot` | IPC `AINA_REBOOT` to PID 1, then exit; init calls `SYS_REBOOT` (PSCI reset) |
| `poweroff` | IPC `AINA_POWEROFF` to PID 1, then exit; init calls `SYS_POWEROFF` (PSCI off) |

Line editing: CR/LF ends a line, backspace/DEL erase, printable ASCII is
echoed, lines cap at 127 chars, ESC sequences are swallowed. Not yet: arrow-key
history recall, and direct kernel-only commands (`tasks`, `mem`,
`peek`/`poke`, `panic`, direct PSCI `reboot`/`poweroff`) deliberately do not
exist at EL0 — `reboot`/`poweroff` above are *requests to PID 1 over IPC*,
acted on by init at the next service boundary (`tests/unit/test_initreboot.sh`).
The default boot is
now PID 1 init supervising this shell (loop variant: fallback table is
just `{sh}`, table wraps and respawns forever, PID 1 never exits;
`tests/unit/test_defaultboot.sh`). The EL1 kernel shell above remains
available opt-in via `make kernshell` / `make shellpoll` for diagnostics
and its acceptance tests.
