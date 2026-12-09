# init as PID 1 — startup and service supervision (AINAOS)

Issue #53 [P6-03]. The first user process owns startup and service
supervision: it boots at EL0 as task 1, spawns services, restarts them when
they exit, crash or are killed, and reaps orphans adopted from dead parents.
Implementation: `user/init/init.S` (EL0 flat program), kernel support in
`kernel/sched/sched.S` and syscalls 15–19 in `kernel/syscall.S`. Acceptance:
`make initelf` + `tests/unit/test_init53.sh` under QEMU.

## Kernel primitives (#53)

Two fields were added to the tail of the TCB (previously free padding after
`fpcr` at +676; `TCB_SIZE` stays 688, and `sched_alloc_slot` already zeroes
+160..688):

| Offset | Field | Meaning |
|---|---|---|
| +680 | `ppid` | parent task id; 0 = none/kernel-owned |
| +684 | `exstat` | exit status recorded at `task_exit`; valid while `EXITED` |

`task_create` and `task_create_user` stamp `ppid = g_current_task` (boot-time
creations get 0; `SYS_EXEC` children get the caller — for init, 1).

`task_exit(x0 = id, x1 = code)` now records the exit code and **reparents**
every live task whose `ppid` was the exiting task to PID 1 (or to 0 when
PID 1 itself exits). Exit-code convention: user `exit(n)` passes `n`
(traditionally 0..255); the kernel uses `139` (128+SIGSEGV) for EL0 fault
kills and `137` (128+SIGKILL) for `SYS_KILL`.

Helpers: `task_reap(id)` returns the exit status and frees the slot
(state → `UNUSED`) iff the task is `EXITED`; `task_kill(id)` marks a live
task `EXITED` with status 137 via `task_exit` (so reparenting happens too).

Slot lifetime is unchanged otherwise: an exited task stays visible in
`tasks` until it is reaped or `sched_alloc_slot` reclaims the slot (#112).

## Syscalls 15–19

| # | Name | Arguments | Result |
|---|---|---|---|
| 15 | `wait` | `x0` = pid, or -1 for any child; `x1` = status-out (32-bit) or 0 | reaped pid; `-ECHILD` if not/no longer a child (or no children for -1); `-EINVAL` for pid 0/out of range; `-EFAULT` for a bad status pointer |
| 16 | `exec` | `x0` = image, `x1` = len, `x2` = argv0 or 0 | child pid (> 0), or a negative errno from the flat loader (`-ENOEXEC`/`-ENOMEM`/`-EINVAL`/`-EFAULT`) |
| 17 | `kill` | `x0` = pid | 0; `-ESRCH` if pid is unused/already exited; `-EPERM` unless caller is the parent, PID 1, or the task itself (self-kill = `exit(137)`, never returns) |
| 18 | `mount` | reserved | `-ENODEV` for now (see below) |
| 19 | `aina_mount` | — | 0 on success; `-EPERM` if caller is not PID 1; `-ENODEV` on non-MT6795 builds; `-EIO`/`-EINVAL` from MMC/GPT/mount layers |

`wait` blocks with the same yield loop as `read`: it re-checks after every
`task_yield` (a child exiting, or its slot being reclaimed, is picked up on
the next pass). `exec` validates the image range and the argv0 string
(byte-wise, ≤256 bytes) before `flat_exec` dereferences them; the syscall
runs on the caller's TTBR0, so user VAs are readable at EL1 and the loader
copies them into the child's slab. The child's kernel stack is
auto-allocated (`task_create_user` with top = 0).

## The init program

`user/init/init.S` runs the acceptance supervision sequence against an
embedded service (`svc.aina`, built from `user/init/svc.S`, which itself
embeds the grandchild `gc.aina` from `user/init/gc.S`):

1. Verify `getpid() == 1`, print `INIT: pid 1 online`.
2. Probe `SYS_MOUNT` (18): prints `INIT: mount deferred (ENODEV: ...)` —
   the number is reserved so init's startup log stays honest.
3. Mount AINA-FS via `SYS_AINA_MOUNT` (19): mounts the "cache" partition,
   prints `INIT: AINA-FS mounted (cache partition)` on success or
   `INIT: AINA-FS mount failed` on error (QEMU builds return `-ENODEV`).
4. Spawn `svc-a` (argv0 selects behaviour): it spawns `gc`, exits 3.
   Init reaps status 3 and restarts (#1); `gc` is adopted by PID 1.
5. `svc-b` faults on a kernel address → kernel kills it (139) → restart (#2).
6. `svc-c` spawns `gc`, sleeps 5 s → init `SYS_KILL`s it (137) → restart (#3).
7. `svc-d` exits 0 → restart count 4 → init drains adopted orphans with
   `wait(-1)` until `-ECHILD`, prints both `INIT: reaped orphan ...` lines,
   then `INIT: PASS supervision complete` and exits 0.

So the acceptance criteria hold in QEMU: boot reaches the supervisor
automatically, a crashed **or killed** service is restarted, and orphans
are adopted and reaped (they do not accumulate).

### Config

The service table is compiled into init for now (the `svc-a..d` sequence
above). A file-based config (`/init.conf` on AINA-FS) replaces it once the
FS read syscalls (open/read) land; the supervision loop is unchanged either
way. The mount half (`SYS_AINA_MOUNT`) is now implemented — init mounts
AINA-FS at startup and logs the result. Reading `/init.conf` is the next
slice. This is an explicit deferral, not a silent omission.

## Limits / next steps

- The default boot image still launches the EL1 kernel shell as task 1
  (issue #26) — switching the default boot to this init waits for an EL0
  shell (`user/sh`, currently a placeholder) to supervise as a service.
  `make initelf` is the opt-in acceptance image; `make test` stays green
  either way.
- No shutdown/reboot request path yet: that arrives with the EL0 shell
  sending IPC to PID 1; there is no signal mechanism (intentionally).
- `wait(pid)` can in principle observe pid reuse if another task reclaims
  the exited slot before the parent waits (same caveat as POSIX pid
  reuse). With `MAX_TASKS = 8` and init reaping promptly this does not
  arise in the acceptance image.
- Hardware acceptance (MT6795 boot reaching PID 1 init, service restart
  under the real shell) follows the #34/#108/#111 on-device checks.
