# SMP secondary bring-up (AINAOS)

Issue #25 [P2-06]. Status: implemented and tested under QEMU. Hardware
bring-up is deferred to First Flash (#16) because enabling PSCI on the phone is
unverified.

## Scope

This change proves that the payload can start the other A53 cores, that a
secondary can install the vector table, enable the MMU with the page tables
core 0 built, reach shared MMIO and report its `MPIDR_EL1`. The `SMP_BRINGUP`
image keeps secondaries parked in `wfi`; the SMP scheduler (`#182`) is a
separate opt-in image (`SMP_SCHED`) and the MT6795 production path.

## SMP scheduler integration (#182)

- `kernel/sched/sched.S` keeps a global TCB array with a spinlock and
  per-CPU current-task/idle/IRQ state (`g_current_task[8]`, `g_idle_tcb[8]`).
  New tasks are placed on the least-loaded online CPU and `task_yield`
  steals from other CPUs when a core has no local READY task.
- Affinity hints are set with `sched_pin_cpu` / `sched_set_affinity`; the
  shell prefers CPU0, the AI supervisor CPU1, and the LLM daemon CPU2.
- SGI 0 is the cross-core reschedule IPI (`gic_send_ipi`); the IRQ handler
  marks `g_percpu_need_resched` and counts the IPI. Idle secondaries park in
  `wfi` and wake on timer/IPI.
- `smp_sched_start` flips `g_smp_sched_release`, wakes parked secondaries,
  and raises SGI 0 to each online secondary. `tests/unit/test_smp_sched.sh`
  boots `-DSMP_SCHED -smp 4` and verifies four CPU-bound workers on four
  distinct cores, delivered IPIs and no faults.

## Method: PSCI `CPU_ON`

The conduit and function ID come from the platform DTB, so they are not
guessed. On this host:

```console
$ qemu-system-aarch64 -M virt,dumpdtb=/tmp/v1.dtb -cpu cortex-a53 -smp 4 -nographic
$ dtc -I dtb -O dts /tmp/v1.dtb | sed -n '/psci {/,/};/p'
	psci {
		migrate = <0xc4000005>;
		cpu_on = <0xc4000003>;
		cpu_off = <0x84000002>;
		cpu_suspend = <0xc4000001>;
		method = "hvc";
		compatible = "arm,psci-0.2\0arm,psci";
	};
```

`-M virt,secure=on` reports the same node. The phone's stock DTB instead says
`method = "smc"`, `cpu_on = <0x84000003>` (`docs/archive/PLAN-2026-11-28.md` §2.5).

| Platform | Conduit | `CPU_ON` ID | Selected by |
|---|---|---|---|
| QEMU virt (secure or not) | `hvc #0` | `0xc4000003` | default |
| MT6795 stock DTB | `smc #0` | `0x84000003` | `-DUART_MT6795` |

`kernel/smp/smp.S` selects the pair at build time. Do not enable the MT6795
path until the phone actually exposes the secure monitor (see caveats below).

`CPU_ON(target_cpu, entry_point, context)` is a standard SMCCC call:

- `x0` = function ID (`0xc4000003` / `0x84000003`)
- `x1` = target affinity (`MPIDR_EL1 & 0xff`; all A53s are in one cluster)
- `x2` = entry point (`secondary_entry`)
- `x3` = context passed to the secondary in `x0`

On success `x0 == 0`; a negative PSCI error (for example, no such CPU) is not
fatal. `smp_init` probes CPUs 1..7, counts the successes, and leaves absent
CPUs alone.

## Secondary entry sequence

`secondary_entry` is entered with the MMU and caches off, `x0` = its private
stack top:

1. `mov sp, x0` — safe before any memory access (the stack lives in `.bss`,
   which core 0 already zeroed).
2. `msr daifset, #0xf` — secondaries do not take interrupts yet.
3. `msr vbar_el1, __vectors_start2` — their own copy of the exception table.
4. `bl mmu_enable` — program `MAIR_EL1`/`TCR_EL1`/`TTBR0_EL1` from the level-1
   table core 0 built, then set `SCTLR_EL1.M/C/I` and invalidate the TLB.
   `mmu_enable` never writes the table, so sharing it is safe.
5. Read `MPIDR_EL1`, print one line under a spinlock, bump `g_smp_online`.
6. Park: `wfi; b park`.

Private stacks are 4 KiB each in `secondary_stacks` (8 slots, one per possible
CPU). `smp_init` waits up to 500 ms for `g_smp_online` to reach the number it
started, so the boot CPU's summary prints after the secondary lines.

## Console serialisation

All cores write the same PL011 FIFO, so an unguarded multi-call `uart_puts`
sequence interleaves character by character. `smp_console_lock` is a
test-and-set spinlock (`ldaxr`/`stxr`, release with `stlr`) held across a whole
secondary line. The boot CPU takes the same lock for its summary.

## Boot integration

`boot/start.S` records the real `MPIDR_EL1` at boot (the old code stored 0) and
calls `smp_init` only in the `-DSMP_BRINGUP` image:

```console
$ make PLATFORM=qemu smpelf
$ qemu-system-aarch64 -M virt -cpu cortex-a53 -smp 4 -m 512M \
      -nographic -nic none -kernel build/ainaos.qemu.smp.elf
```

The normal image is unchanged: it does not start secondaries, so existing boot,
IRQ, timer and shell behaviour is untouched.

## Evidence (QEMU 6.2, 2026-12-08)

```console
$ qemu-system-aarch64 -M virt -cpu cortex-a53 -smp 4 -m 512M \
      -nographic -nic none -kernel build/ainaos.qemu.smp.elf </dev/null
AINAOS boot/start.S v0.1 — entry OK
AINAOS v0.1
MMU: enabled (1GB blocks, Normal WB RAM, Device MMIO)
SMP: cpu 3 online mpidr=0x0000000080000003
SMP: cpu 2 online mpidr=0x0000000080000002
SMP: cpu 1 online mpidr=0x0000000080000001
SMP: started 3 secondary core(s)
SMP: online 3
```

Single-core fallback (`-smp 1`):

```console
SMP: started 0 secondary core(s)
SMP: no secondary cores (single-core boot)
```

`virt,secure=on` with `-smp 4` produces the same three `online` lines after the
EL3 → non-secure EL1 drop.

`tests/unit/test_smp.sh` (part of `make test`) enforces all three cases: four
CPUs on `virt`, four CPUs on `virt,secure=on`, and the single-core fallback.
It also fails on a data abort, undefined instruction or panic in any run.

## Caveats / next steps

- **MT6795 is compiled, not tested.** The stock DTB advertises SMC, but
  whether LK/ATF leaves a PSCI monitor callable from non-secure EL1 is unknown.
  Test this during First Flash (#16); a fault there must not brick the boot
  chain (never reflash `preloader`; back up `boot`/`recovery`/`lk`/`nvram`).
- **Legacy release address not implemented.** If PSCI `CPU_ON` fails on the
  phone, the fallback from `docs/archive/PLAN-2026-11-28.md` §3.5 is `mt-boot` at `0x40000200`. That
  needs its own bring-up and evidence.
- **Scheduler is now SMP-aware (#182).** Per-CPU current/idle state, a
  spinlocked global run queue with steal-based load balancing, affinity
  hints, reschedule IPIs and idle `wfi` parking are implemented and covered by
  the `SMP_SCHED` 4-core test; `SMP_BRINGUP` behaviour is preserved for the
  existing `test_smp.sh` cases.

## References

- `kernel/smp/smp.S` — `smp_init`, `secondary_entry`, console spinlock
- `hal/mmu_hal.S` — `mmu_enable` (shared by core 0 and secondaries)
- `boot/start.S` — `MPIDR_EL1` record and `SMP_BRINGUP` call site
- `tests/unit/test_smp.sh` — QEMU acceptance test
- `docs/archive/PLAN-2026-11-28.md` §2.5 (phone PSCI node), §3.5 (SMP plan)
- ARM PSCI 0.2 / SMCCC 1.0
