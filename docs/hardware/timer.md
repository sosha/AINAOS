# Generic timer and timekeeping (AINAOS)

Issue #23 [P2-04]. Status: implemented and tested under QEMU.

## System registers (ARMv8-A, EL1)

| Register | Access | Purpose |
|---|---|---|
| `CNTFRQ_EL0` | read | Counter frequency in Hz (set by firmware) |
| `CNTPCT_EL0` | read | Physical counter value (free-running, 64-bit) |
| `CNTP_CVAL_EL0` | write | Physical timer absolute compare value |
| `CNTP_TVAL_EL0` | write | Physical timer relative value (unused here) |
| `CNTP_CTL_EL0` | write | Control: bit0 ENABLE, bit1 IMASK, bit2 ISTATUS |
| `CNTP_VAL_EL0` | read | Physical timer current value |

There is no MMIO in this driver: the generic timer is entirely
system-register driven. The interrupt itself is the standard **PPI 30**
(physical timer), routed through the GIC (`hal/gic_hal.S`).

## Units

| Function | Argument | Unit |
|---|---|---|
| `udelay(x0)` | `x0` | **microseconds** |
| `msleep(x0)` | `x0` | **milliseconds** |
| `timer_uptime_ns()` | — | returns nanoseconds |
| `timer_uptime_ms()` | — | returns milliseconds |
| `timer_tick_count()` | — | returns 100 Hz ticks since boot |

`udelay(1000000)` is therefore one second, as the acceptance criterion
requires. This matches the usual Linux naming.

## Driver API

| Function | Signature | Description |
|---|---|---|
| `timer_init` | `()` | Read `CNTFRQ_EL0` (default 25 MHz if zero), arm the first compare, enable `CNTP_CTL_EL0`, route the board timer PPI (`g_board_timer_ppi`, 30) |
| `timer_rearm` | `()` | Program the next absolute compare value (`CNTP_CVAL_EL0`) |
| `timer_tick` | `()` | Increment `g_tick_counter` (called from the IRQ handler) |
| `timer_tick_count` | `() -> x0` | Ticks since boot (100 Hz) |
| `timer_ticks` | `() -> x0` | Raw `CNTPCT_EL0` |
| `timer_uptime_ns` | `() -> x0` | Monotonic nanoseconds since boot |
| `timer_uptime_ms` | `() -> x0` | Monotonic milliseconds since boot |
| `udelay` | `(x0=us)` | Busy-wait microseconds |
| `msleep` | `(x0=ms)` | Busy-wait milliseconds |
| `timer_dump` | `()` | Print uptime (bring-up debug) |

## Why `CNTP_CVAL` and not `CNTP_TVAL`

The generic timer is **level-sensitive**: once the compare fires, the
condition stays asserted until a *future* compare value is programmed. If the
handler re-arms with `CNTP_TVAL = freq/100`, that value is measured from the
moment of the re-arm — i.e. after the exception entry and handler prologue.
That latency is added to every period, so a nominal 100 Hz tick actually runs
slow (about 4% under QEMU, measured: 192 ticks in 2 s instead of 200).

`timer_rearm` instead keeps an accumulated absolute deadline in
`g_timer_next_cmp` and adds exactly one period each tick:

```
next = g_timer_next_cmp + CNTFRQ/100
if (next <= CNTPCT) next = CNTPCT + CNTFRQ/100   // late: resync, no storm
g_timer_next_cmp = next
CNTP_CVAL_EL0 = next
```

The average tick rate is then locked to `CNTFRQ` regardless of handler
latency. Measured drift after the change: **0 ticks over a 2 s window**.

## Overflow-safe uptime

`timer_uptime_ns` does **not** compute `ticks * 1e9 / freq`: at 62.5 MHz that
intermediate product overflows a 64-bit register after ~295 s. It splits the
counter first:

```
ns = (ticks / freq) * 1e9 + ((ticks % freq) * 1e9) / freq
```

`ticks % freq < freq ≤ 1 GHz`, so the remainder product stays below `1e18`.
This keeps `timer_uptime_ns`, `task_sleep` deadlines and `sched_wake` correct
past five minutes and for the 10-minute soak.

## IRQ path

```
vector slot 5 (IRQ, SPx)
  └─ irq_handler            (kernel/irq/irq.S)
       ├─ gic_ack()         → IRQ ID
       ├─ g_irq_counter++
       ├─ if ID == 30:
       │     timer_rearm()  → next CNTP_CVAL
       │     timer_tick()   → g_tick_counter++
       │     sched_wake()   → SLEEPING → READY when a deadline passed
       ├─ gic_eoi(ID)
       └─ eret              → back to the interrupted instruction
```

The handler never switches tasks (issue #96). It runs to completion and
returns to the interrupted instruction; the cooperative scheduler switches on
the next `task_yield`.

## Testing

- `tests/unit/test_timer.sh` (part of `make test`) builds the
  `-DCORE_SELFTEST` image and checks:
  - `udelay(1000000)` elapsed ≈ 1 s (measured `delta_ns` 0.9–1.2 s);
  - `g_tick_counter` tracks `CNTPCT` within 1% over a 2 s window.
- `make timer-soak` runs the opt-in 10-minute stability soak
  (`tests/soak/timer_soak.sh`), the acceptance criterion for #23.

## MT6795 hardware: CNTPCT_EL0 frozen, PMU fallback (#105/#137)

On the BLU Pure XL, `CNTFRQ_EL0` reads 13 MHz but `CNTPCT_EL0` never
advances under AINAOS: probes read exactly 0 (`PCT=0`, delta 0 over a
2M-iteration spin), i.e. the arch-timer counter clock is left gated
by LK. The stock DTB's `arm,armv8-timer` node carries no clock
provider, and the `APXGPT` block at `0x10008000` (13 MHz in the DTB)
also never counted in probes, so there is no usable free-running
counter to re-enable from EL1 today.

Driver behaviour (`hal/timer_hal.S`):

- `timer_init` measures the CNTPCT delta over a ~200k spin; a zero
  delta selects the PMU fallback: `PMCR_EL0.E=1` (DP=0, one tick per
  core cycle), `PMCNTENSET_EL0.C` set, epoch recorded in
  `g_timer_pmu_epoch`, assumed rate 1.5 GHz in `g_timer_pmu_freq`
  (`g_timer_use_pmu=1`). PMCCNTR was probed ticking (~1 tick per
  2-instruction spin iteration).
- `udelay`/`timer_uptime_ns` use PMCCNTR when selected; both paths
  are spin-capped (`ticks*4 + 100k` PMU reads; `cycles*128 + 100k`
  CNTPCT reads) so a frozen counter degrades to a bounded spin
  instead of hanging — this cap is what un-wedged `mmc_init`.
- Waits are therefore approximate (±~30% at the assumed PMU rate),
  which is ample for the MMC timeout budgets that consume them.

On-device status (2026-12-10/11): `mmc_init` completes on hardware
with these builds (all command/data waits return). Honest caveat:
the on-screen `TMODE=` readout added for this check scrolled off
the dashboard tile before capture, so PMU *engagement* specifically
on device was not directly confirmed — capture it if timer work
resumes.

## References

- `hal/timer_hal.S` — implementation
- `kernel/irq/irq.S` — tick and wake hooks
- `docs/hardware/gic.md` — PPI 30 routing
- `docs/archive/PLAN-2026-11-28.md` §4 Phase 2, task 4
