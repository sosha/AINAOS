# init as PID 1 — startup and service supervision (AINAOS)

Issue #53 [P6-03]. The first user process owns startup and service
supervision: it boots at EL0 as task 1, spawns services, restarts them when
they exit, crash or are killed, and reaps orphans adopted from dead parents.
Implementation: `user/init/init.S` (EL0 flat program), kernel support in
`kernel/sched/sched.S` and syscalls 15–30 in `kernel/syscall.S`. Acceptance:
`make initelf` + `tests/unit/test_init53.sh` under QEMU; the AINA-FS
open/read/write/close/lseek/fstat/unlink/mkdir/rename surface (20–26, 29–30) and `/init.conf`
parsing into the service table are accepted by `make initfself` +
`tests/unit/test_ainafs_syscall.sh` (RAM-stub FS image mounted at boot).
The EL0 shell (`user/sh/sh.S`) is accepted by
`tests/unit/test_el0sh.sh`: an `/init.conf` table of two `service sh`
entries, driven over serial through help/echo/pid/uptime/exit, with init
reaping each shell exit and respawning the next entry. The **default
boot** (`make build` / `make qemu` / `boot.img`) is now PID 1 init + EL0
shell: it links the loop-forever init variant (`-DINIT_LOOP_DEFAULT`,
fallback table `{sh}`, table wraps instead of PASS+exit), accepted by
`tests/unit/test_defaultboot.sh`. The EL1 kernel shell remains opt-in
via `make kernshell` / `make shellpoll`. Shutdown/reboot requests over IPC
(EL0 shell `reboot`/`poweroff` → PID 1 mailbox → syscalls 27/28) are
accepted by `tests/unit/test_initreboot.sh`. Exec-by-path from AINA-FS
(`/bin/<name>` first, embedded images as fallback) is accepted by
`tests/unit/test_execpath.sh`.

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

## Syscalls 15–30

| # | Name | Arguments | Result |
|---|---|---|---|
| 15 | `wait` | `x0` = pid, or -1 for any child; `x1` = status-out (32-bit) or 0 | reaped pid; `-ECHILD` if not/no longer a child (or no children for -1); `-EINVAL` for pid 0/out of range; `-EFAULT` for a bad status pointer |
| 16 | `exec` | `x0` = image, `x1` = len, `x2` = argv0 or 0 | child pid (> 0), or a negative errno from the flat loader (`-ENOEXEC`/`-ENOMEM`/`-EINVAL`/`-EFAULT`) |
| 17 | `kill` | `x0` = pid | 0; `-ESRCH` if pid is unused/already exited; `-EPERM` unless caller is the parent, PID 1, or the task itself (self-kill = `exit(137)`, never returns) |
| 18 | `mount` | reserved | `-ENODEV` for now (see below) |
| 19 | `aina_mount` | — | 0 on success; `-EPERM` if caller is not PID 1; `-ENODEV` on builds without `ainafs.S`; `-EIO`/`-EINVAL` from MMC/GPT/mount layers |
| 20 | `aina_open` | `x0` = path (NUL-terminated, ≤255 chars); `x1` = flags: access mode bits 0–1 (0 RDONLY, 1 WRONLY, 2 RDWR), `O_CREAT` 0x40, `O_TRUNC` 0x200 | fd ≥ 3 (16 owner-checked slots); `-ENOENT`/`-ENOTDIR`/`-EISDIR`/`-EMFILE`/`-ENODEV`/`-EFAULT`/`-EINVAL` |
| 21 | `aina_read` | `x0` = fd, `x1` = buf, `x2` = count | bytes read (0 at EOF); `-EBADF` for closed/wrong-owner/WRONLY fds |
| 22 | `aina_write` | `x0` = fd, `x1` = buf, `x2` = count | bytes written; `-EBADF` for RDONLY fds; `-ENOSPC`/`-EIO` from AINA-FS |
| 23 | `aina_close` | `x0` = fd | 0; `-EBADF` if not open by this task |
| 24 | `aina_lseek` | `x0` = fd, `x1` = signed offset, `x2` = whence (0 `SEEK_SET`, 1 `SEEK_CUR`, 2 `SEEK_END`) | new position; `-EINVAL` for bad whence or a negative result; `-EBADF` if not open by this task |
| 25 | `aina_fstat` | `x0` = fd, `x1` = out (24 bytes: `+0` u64 inode, `+8` u64 size, `+16` u32 mode, `+20` u32 flags) | 0; `-EBADF`/`-EFAULT`. Stat-by-path is open+fstat+close from userland |
| 26 | `aina_unlink` | `x0` = path (same copying/resolution rules as `aina_open`) | 0; `-ENOENT`/`-ENOTDIR`/`-EISDIR` (directories are rejected here; `afs_unlink` itself does not check) |
| 27 | `reboot` | — | never returns on success (PSCI `SYSTEM_RESET`); `-EPERM` unless PID 1, `-EIO` if the firmware refuses the call |
| 28 | `poweroff` | — | never returns on success (PSCI `SYSTEM_OFF`); `-EPERM` unless PID 1, `-EIO` if the firmware refuses the call |
| 29 | `aina_mkdir` | `x0` = path (same copying/resolution rules); `x1` = mode permission bits (0 → 0755; `S_IFDIR` forced) | 0; `-EEXIST`/`-ENOENT`/`-ENOTDIR`/`-ENODEV`/`-EFAULT`/`-EINVAL`. Creates `.`/`..` entries in the new directory |
| 30 | `aina_rename` | `x0` = oldpath, `x1` = newpath (both resolved like `aina_open`) | 0; `-EEXIST` if the destination exists (no replace semantics), `-ENOENT`, `-EINVAL` (moving a directory into itself), `-ENODEV`/`-EFAULT` |

`wait` blocks with the same yield loop as `read`: it re-checks after every
`task_yield` (a child exiting, or its slot being reclaimed, is picked up on
the next pass). `exec` validates the image range and the argv0 string
(byte-wise, ≤256 bytes) before `flat_exec` dereferences them; the syscall
runs on the caller's TTBR0, so user VAs are readable at EL1 and the loader
copies them into the child's slab. The child's kernel stack is
auto-allocated (`task_create_user` with top = 0).

The AINA-FS file syscalls (20–26, 29–30) keep a 16-slot fd table (fds ≥ 3,
owner-pid checked, per-fd position). `aina_open` copies
the path to a kernel buffer (byte-wise validation, ≤256 bytes), walks
components from the root inode with `afs_lookup` (`.` skipped; missing
final component created under `O_CREAT`; directories rejected with
`-EISDIR`), and `O_TRUNC` zeroes the inode size. Reads/writes call
`afs_read_file`/`afs_write_file` at the fd position and advance it;
`aina_lseek` repositions it (`SEEK_END` reads the inode size), `aina_fstat`
reports inode/size/mode/flags, and `aina_unlink` resolves the parent path
and calls `afs_unlink`. `aina_mkdir` (29) resolves the parent the same way
(`fs_resolve_parent` helper) and calls `afs_create` with `S_IFDIR`, then
adds `.`/`..` entries to the new directory; `aina_rename` (30) resolves
both parents, verifies the old entry exists, rejects moving a directory
into itself (`-EINVAL`), and calls `afs_rename` (destination must not
exist: `-EEXIST`, no POSIX replace; `..` entries inside a renamed
directory keep pointing at the old parent — same limitation as the host
tool). Directory scans skip unlink/rename tombstones (`afs_lookup` treats
`name_len > 0` with inode 0 as a deleted entry, not end-of-entries), which
rename relies on to find entries appended after a removed one.
Because AINA-FS helpers nest 4 KiB block buffers on the caller's kernel
stack, per-task kernel stacks are 32 KiB (stride 32768 in
`kernel/sched/sched.S`, all explicit stack-top sites updated). Builds
without `ainafs.S` linked (plain QEMU) return `-ENODEV` from 19–26 and 29–30.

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
4. Read `/init.conf` via `SYS_AINA_OPEN`/`READ`/`CLOSE` (20/21/23) into a
   stack buffer (8 KiB cap: 8191 bytes read, raised from 1023 in this
   slice — `tests/unit/test_ainafs_syscall.sh` pads its `/init.conf`
   past byte 1023 to prove the larger cap), log `INIT: /init.conf:` +
   contents +
   `INIT: /init.conf done`, then parse `service <name>` lines (max 16;
   `#` comments, blank and unknown lines ignored; names NUL-terminated in
   place) into the service table and log `INIT: init.conf services=N`.
   When open fails (`INIT: /init.conf unavailable ...`, plain QEMU) or no
   service lines are found (`... has no services ...`), the compiled-in
   `svc-a..d` table below is used instead.
5. Spawn the next table service (steps 5–8 use the compiled-in fallback
   order/names; a file table can reorder/rename — the acceptance FS test
   runs `worker-d,a,b,c` from the file). `svc-a` (argv0 selects behaviour)
   spawns `gc`, exits 3. Init reaps status 3 and restarts (#1); `gc` is
   adopted by PID 1.
6. `svc-b` faults on a kernel address → kernel kills it (139) → restart (#2).
7. `svc-c` spawns `gc`, sleeps 5 s → init `SYS_KILL`s it (137) → restart (#3).
8. `svc-d` runs the FS probe (`O_CREAT|O_TRUNC` write + readback compare +
   `fstat` + `lseek` tail-read + `unlink`/reopen-`-ENOENT` + `mkdir`
   (+`-EEXIST` on retry), a file created inside the new directory, then
   `rename` of that file (old path gone, new path reads back) via syscalls
   20–26, 29–30; silent exit(0) where no FS is linked), exits 0 → restart count 4 →
   init drains adopted orphans with `wait(-1)` until `-ECHILD`, prints both
   `INIT: reaped orphan ...` lines, then `INIT: PASS supervision complete`
   and exits 0.

So the acceptance criteria hold in QEMU: boot reaches the supervisor
automatically, a crashed **or killed** service is restarted, and orphans
are adopted and reaped (they do not accumulate).

Between services (after logging each reap, before advancing/wrapping/
draining) init polls its IPC mailbox once, non-blockingly: the EL0 shell's
`reboot`/`poweroff` queue `AINA_REBOOT`/`AINA_POWEROFF` there and exit, and
init acts on the request via syscalls 27/28 (see Limits).

### Config

The service table comes from `/init.conf` (`service <name>` lines parsed
at startup, max 16; the 1152-byte stack buffer holding the file copy and
the parsed name pointers stays allocated for the supervision lifetime).
Missing/unreadable file or a file with no `service` lines falls back to
the compiled-in table: `svc-a..d` in the acceptance variant, or just
`{sh}` in the default-boot loop variant (`INIT_LOOP_DEFAULT`), where
supervision also wraps to the first entry forever instead of printing
PASS and exiting — PID 1 must never exit on the default boot. In the acceptance image a table name is
passed as argv0 to a service image. At spawn time init first tries a
distinct binary from AINA-FS (`init_try_fs_load`): `/bin/<name>` — or the
name verbatim when it begins with `/` — is opened `O_RDONLY` (20), read
into a 64 KiB BSS exec buffer (21), and `SYS_EXEC`d with the name as
argv0 (log: `INIT: loading /bin/<name> from AINA-FS`). Any failure —
file absent, no FS, read error, image larger than the 64 KiB buffer, or
`SYS_EXEC` rejecting the image — falls back to the embedded selection
above; failures after a successful open are logged
(`... failed/too large ... (using embedded image)`), while a simply
absent file stays silent so existing tables behave exactly as before
when `/bin/<name>` is absent. Accepted by `tests/unit/test_execpath.sh`,
which stores the `sh` flat image at `/bin/custom`: the non-`sh` name runs
the shell from the FS (banner + commands), then `sh` runs from the
embedded image (`/bin/sh` absent). The `/init.conf` read cap is 8 KiB
(8191 bytes; raised from 1023 — larger configs are future work).

## Limits / next steps

- The default boot image now launches PID 1 init + the EL0 shell service
  (loop variant, fallback table `{sh}`; `make build` / `boot.img` /
  `make qemu`, accepted by `tests/unit/test_defaultboot.sh`). The EL1
  kernel shell is opt-in via `make kernshell` (interrupt RX) or
  `make shellpoll` (polled RX); its acceptance tests build those images
  explicitly. The acceptance images (`initelf`/`initfself`) keep the
  exit-after-PASS init variant.
- Shutdown/reboot requests arrive over IPC, at service boundaries only:
  a service sends `AINA_REBOOT`/`AINA_POWEROFF` to PID 1 (`SYS_IPC_SEND`,
  12) and exits; after reaping it, init polls its mailbox non-blockingly
  (`init_poll_ipc`, one message per boundary, unknown payloads ignored)
  and calls the PID-1-only `SYS_REBOOT`/`SYS_POWEROFF` (27/28, PSCI via
  SMC on MT6795 / HVC on QEMU). There is no signal/preemption path by
  design, so a still-running service is never interrupted mid-flight. If
  the firmware refuses (bare LK payload), init logs
  `INIT: SYS_REBOOT failed (continuing supervision)` and keeps running.
  Accepted by `tests/unit/test_initreboot.sh` (QEMU: reset reboots the
  guest, poweroff exits the emulator).
- `wait(pid)` can in principle observe pid reuse if another task reclaims
  the exited slot before the parent waits (same caveat as POSIX pid
  reuse). With `MAX_TASKS = 8` and init reaping promptly this does not
  arise in the acceptance image.
- Hardware acceptance (MT6795 default boot reaching PID 1 init and the
  EL0 `sh>` prompt over UART0) follows the #34/#108/#111 on-device
  checks: until the MSDC clock fix (#108) the cache mount fails cleanly
  and init falls back to `{sh}` (and to the embedded service images for
  exec-by-path), and shell input delivery depends on the
  INTID 123 RX routing (#111).
                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        # Samsung S6E3HA0 Init Sequence Extraction & Panel Specification (#39)

> **Superseded:** the recovered init sequence and register map now live in
> `docs/hardware/s6e3ha0-init.md` (from the stock kernel binary) and
> `docs/hardware/mt6795-dsi-init.md` (DSI/PHY). This early stub is kept
> only for provenance; note it mislabels the TX0 base as DSI0.

This document extracts panel specifications and initialization details for the Samsung S6E3HA0 WQHD display on the BLU Pure XL / MediaTek MT6795 from the LK reference material and stock runtime evidence.

---

## 1. Panel Identification

- **Panel Name:** `gn_smd_s6e3ha0_wqhd`
- **Manufacturer & Model:** Samsung S6E3HA0 AMOLED
- **Resolution:** 1440 × 2560 pixels (WQHD)
- **Interface:** MIPI DSI
- **Operation Mode:** **DSI Command Mode** (`cmd_mode`)
- **Kernel Boot Argument:** LK and the stock bootloader populate `lcm=1-gn_smd_s6e3ha0_wqhd` in the kernel command line.

---

## 2. LK and DSI Driver Architecture

- **DSI Controllers:** MT6795 provides dual DSI controllers (`DSI0` at `0x10215000` / `DSI1`). S6E3HA0 runs on DSI0 in command mode.
- **DDP (Display Data Path):** OVL0/OVL1 -> RDMA0/RDMA1 -> Color0/Color1 -> AAL -> Gamma -> UFOE -> Split0 -> DSI0.
- **Command Queue (`cmdq`):** DCS (Display Command Set) commands are sent through the MTK DSI command queue using Type-0, Type-1, Type-2, and Type-3 packets with BTA (Bus Turnaround) for readback support (`DSI_dcs_read_lcm_reg_v2`).

---

## 3. Initialization Sequence Summary

1. **Power & Reset Sequencing:**
   - VSP / VSN power rails enabled via PMIC (MT6397 / MT6331 regulators).
   - HW Reset pin pulsed low then high via GPIO / DISP_REG.
2. **DSI Link Setup:**
   - DSI PLL configuration (26 MHz crystal reference up to multi-GHz DSI clock lanes).
   - LP (Low Power) mode transition for initial DCS command transmission.
3. **DCS Command Tranches (S6E3HA0 Standard):**
   - Software Reset (`0x01`).
   - Sleep Out (`0x11`).
   - Display ON (`0x29`).
   - Custom manufacturer initialization registers (Gamma curve tuning, brightness control, tearing effect line configuration via DCS pages).

---

## 4. Status & Unblocked Work
- With `gn_smd_s6e3ha0_wqhd` confirmed as the sole target panel (replacing older incorrect assumptions of `r63417` or `nt35590`), subsequent display driv