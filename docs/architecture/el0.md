# EL0, the syscall ABI and per-process page tables (AINAOS)

Issue #51 [P6-01]. Status: implemented and tested under QEMU (`make el0elf`,
`tests/unit/test_el0.sh`). The first real user program runs unprivileged at
EL0, uses `svc #0` for every kernel service, and cannot read kernel memory.

## Scope

This is the minimum that makes "user mode" true rather than nominal:

- A task can be created with a user entry point and a user stack.
- EL0 runs with its own translation table (`TTBR0_EL1`).
- SVC from EL0 enters a dedicated vector slot and returns with all user
  registers intact.
- A bad user pointer is rejected with `-EFAULT` before the kernel dereferences
  it.
- Any other EL0 exception kills the task. It never panics the kernel.

It is deliberately **not** an ELF loader yet: the kernel creates the process
and copies a position-independent program into a fixed 2 MB slab. Spawning
from EL0 exists since #53 (`SYS_EXEC`, #16, backed by the #52 flat loader);
see `docs/hardware/init.md`. See "Limits" below.

## Address space

| Range | Size | Purpose | Attributes |
|---|---|---|---|
| `0x0000_0000_4000_0000`–`+0x20_0000` | 2 MB | one task's user window (code + stack) | Normal WB, EL0/EL1 RW, `nG` |
| `0x0000_0000_4008_0000` | — | kernel image (identity map) | Normal WB, EL1 only |
| `0x0000_0000_0000_0000`–`0x3FFF_FFFF` | 1 GB | MMIO | Device, EL1 only |
| `0x0000_0000_4000_0000`–`0x7FFF_FFFF` | 1 GB | RAM | Normal WB, EL1 only |

The user window is at a **fixed virtual address for every task**. What differs
per task is the physical slab it maps:

```
user VA 0x0000004000000000 + off  ->  PA 0x50000000 + id * 0x200000 + off
```

with `id` 1…7 (task 0 is the kernel idle task). The slab is 2 MB, so the whole
window resolves to one level-2 block entry. Slabs live inside the identity-mapped
RAM, which lets the kernel copy the program in through the physical address and
validate user pointers by range.

### Page tables

`user_space_create(id)` in `hal/mmu_hal.S` builds, per task, a 4 KB level-1
table and a 4 KB level-2 table:

1. Copy all 512 entries of the kernel level-1 table. This keeps kernel text,
   stacks, vectors and UART mapped for EL1 while the task runs, with the
   kernel's EL1-only permissions.
2. Replace entry 256 (`0x4000000000 >> 30`) with a table descriptor for the
   task's level-2 table.
3. Level-2 entry 0 maps `PA = 0x50000000 + id*2 MB` as a 2 MB block with the
   user attributes. All other entries are invalid, so any offset outside the
   slab faults instead of aliasing other RAM.

`task_yield` loads `TTBR0_EL1` from the TCB whenever the selected task's base
differs from the current one, followed by `dsb ish` / `tlbi vmalle1` / `dsb ish`
/ `isb`. The kernel keeps using `TTBR0` (there is no `TTBR1` split yet), so the
cloned entries are what keep the kernel running after the switch.

### Descriptor encoding (the bug that mattered)

The acceptance test initially died with an **access flag fault** at the first
EL0 instruction, which is what forced a full re-check of the descriptor bits:

| Field | Bits | Device (kernel) | Normal (kernel) | User block |
|---|---|---|---|---|
| Block | `[1:0]` | `01` | `01` | `01` |
| AttrIndx | `[4:2]` | `000` | `001` | `001` |
| AP | `[7:6]` | `00` | `00` | `01` |
| SH | `[9:8]` | `00` | `11` | `11` |
| AF | `[10]` | `1` | `1` | `1` |
| nG | `[11]` | `0` | `0` | `1` |
| Value | | `0x401` | `0x705` | `0xF45` |

Two errors were found in the pre-#51 code: `AttrIndx`/`SH` were placed at
`[11:8]`/`[5:4]`, so RAM was actually mapped with the **Device** attribute
index, and the user block was first written as `0xB45`, i.e. without AF.

For the EL1&0 regime, `AP[2:1] = 00` means "EL1 RW, EL0 no access" and is
executable at EL1; `AP[2:1] = 01` means EL0/EL1 RW and is **XN at EL1**. The
kernel identity map therefore must stay `AP=00`, and user slabs use `AP=01`.
QEMU's `target/arm/ptw.c` (`simple_ap_to_rw_prot_is_user`) and the ARM ARM D5
lower-attribute table agree on this encoding.

## Creating a user task

`task_create_user(x0=entry, x1=kernel_stack_top, x2=user_stack_top)` allocates
the next TCB and fills it for a first `eret` to EL0:

- `ttbr0` = `user_space_create(id)`
- `sp` = `kernel_stack_top` (this is `SP_EL1`; it is the task's kernel stack)
- TCB `x19` = `user_stack_top`, consumed by the trampoline
- `elr` = `entry`, `spsr` = `0x340` (EL0t, `D/A/F` masked, IRQs enabled)
- resume point = `user_trampoline`, which does `msr sp_el0, x19`, clears `x19`
  and `eret`s.

On a context switch this task is resumed through the normal coroutine path up to
`user_trampoline`; `sp_el0` then holds the user stack for `svc` handling.
`g_current_task` (not `TPIDR_EL0`) is the source of truth for the running id.

## SVC entry and frame

Vector slot 8 (synchronous, lower EL AArch64) is `el0_sync_entry` in
`kernel/el0.S`.

```
SVC frame (288 bytes, 16-byte aligned, on the task kernel stack)
  +0    x0..x29 (15 pairs)
  +240  x30
  +248  ELR_EL1
  +256  SPSR_EL1
  +264  SP_EL0
  +272  ESR_EL1
```

The entry saves the full frame (a syscall may block, and another task runs
before this one resumes), decodes `ESR_EL1[31:26]`, and branches:

- `0x15` (SVC from AArch64): unmask IRQs (`sleep`/`yield` need the tick), load
  `x0–x7`, call `syscall_dispatch`, mask IRQs, store the result over the saved
  `x0`, restore every register and `eret`.
- anything else: print `EL0: killed task <id> ESR=… FAR=…`, mark the task
  `EXITED` and yield away. This is the path that isolates kernel memory.

**No ELR arithmetic is needed for SVC.** The ARM ARM defines the preferred
return address of an SVC as the instruction *after* it, and the hardware
already writes that into `ELR_EL1`. The first implementation added 4 and
skipped into the string data, producing an undefined-instruction kill at offset
`0x108` — a useful reminder to check the exception model rather than assume
abort semantics.

IRQs from EL0 use vector slot 9 and reach the normal `irq_handler`; the handler
saves the interrupted context on the same kernel stack.

## Syscall ABI

`svc #0`, `x8` = number, `x0–x5` = arguments, result in `x0`. Failures return a
negative errno (not a separate status register).

| # | Name | Arguments | Result |
|---|---|---|---|
| 0 | `exit` | `x0` = code | does not return |
| 1 | `write` | `x0` = fd, `x1` = buf, `x2` = count | bytes written, or `-EBADF`/`-EFAULT` |
| 2 | `yield` | — | 0 |
| 3 | `peek` | `x0` = index | value (monitor placeholder) |
| 4 | `poke` | `x0` = index, `x1` = value | 0 (monitor placeholder) |
| 5 | `read` | `x0` = fd, `x1` = buf, `x2` = count | bytes read |
| 6 | `sleep` | `x0` = milliseconds | 0 |
| 7 | `getpid` | — | process/address-space group id (> 0; shared by sibling threads) |
| 8 | `time` | — | monotonic ns since boot |
| 9 | `fb_info` | `x0` = out `{va,w,h,stride,fmt}` | 0, or `-ENODEV`/`-EFAULT` (windowed owner: surface VA + window geometry, #56) |
| 10 | `fb_flush` | — | 0 (windowed owner: composites its surface first, #56) |
| 11 | `input_read` | `x0` = nonblock | byte (0..255) or `-EAGAIN` |
| 12 | `ipc_send` | `x0` = dst pid, `x1` = buf, `x2` = len | bytes sent, or `-errno` |
| 13 | `ipc_recv` | `x0` = src-out or 0, `x1` = buf, `x2` = maxlen, `x3` = nonblock | bytes, or `-errno` |
| 14 | `shm_map` | `x0` = region id, `x1` = size | user VA, or `-EINVAL` |
| 15 | `wait` | `x0` = pid or -1, `x1` = status-out or 0 | reaped pid, or `-ECHILD` (#53) |
| 16 | `exec` | `x0` = image, `x1` = len, `x2` = argv0 or 0 | child pid, or `-errno` (#53) |
| 17 | `kill` | `x0` = pid | 0, or `-ESRCH`/`-EPERM`/`-EINVAL` (#53) |
| 18 | `mount` | (reserved) | `-ENODEV` until the AINA-FS syscall surface lands (#53) |
| 19 | `aina_mount` | — | 0, or `-EPERM` (non-PID-1) / `-ENODEV` / `-EIO` (#53) |
| 20 | `aina_open` | `x0` = path, `x1` = flags (access 0–2, `O_CREAT=0x40`, `O_TRUNC=0x200`) | fd ≥ 3, or `-ENOENT`/`-EISDIR`/`-ENODEV`/`-EMFILE` (#53) |
| 21 | `aina_read` | `x0` = fd, `x1` = buf, `x2` = count | bytes read, or `-EBADF`/`-EFAULT` (#53) |
| 22 | `aina_write` | `x0` = fd, `x1` = buf, `x2` = count | bytes written, or `-EBADF`/`-EFAULT` (#53) |
| 23 | `aina_close` | `x0` = fd | 0, or `-EBADF` (#53) |
| 24 | `aina_lseek` | `x0` = fd, `x1` = signed offset, `x2` = whence (0 SET, 1 CUR, 2 END) | new position, or `-EBADF`/`-EINVAL` (#53) |
| 25 | `aina_fstat` | `x0` = fd, `x1` = out 24 B `{+0 u64 inode, +8 u64 size, +16 u32 mode, +20 u32 flags}` | 0, or `-EBADF`/`-EFAULT` (#53) |
| 26 | `aina_unlink` | `x0` = path | 0, or `-ENOENT`/`-ENOTDIR`/`-EISDIR`/`-ENODEV` (#53) |
| 27 | `reboot` | — | does not return on success (PSCI `SYSTEM_RESET`); `-EPERM` unless PID 1, `-EIO` if firmware refuses (#53) |
| 28 | `poweroff` | — | does not return on success (PSCI `SYSTEM_OFF`); `-EPERM` unless PID 1, `-EIO` if firmware refuses (#53) |
| 29 | `aina_mkdir` | `x0` = path, `x1` = mode (permission bits; 0 → 0755) | 0, or `-EEXIST`/`-ENOENT`/`-ENOTDIR`/`-ENODEV` (#53) |
| 30 | `aina_rename` | `x0` = oldpath, `x1` = newpath | 0, or `-EEXIST` (destination exists: no replace) / `-ENOENT` / `-EINVAL` (dir into itself) / `-ENODEV` (#53) |
| 35 | `touch_read` | `x0` = out `{type,x,y,seq}`, `x1` = nonblock | 0, or `-ESRCH` (not window owner) / `-EFAULT` / `-EAGAIN` (#56 windowed apps) |
| 38 | `thread_create` | `x0` = entry, `x1` = user stack top, `x2` = initial argument | thread id, or `-EFAULT` / `-EINVAL` |

Error numbers currently used: `EPERM = -1`, `ESRCH = -3`, `EBADF = -9`,
`ECHILD = -10`, `EAGAIN = -11`, `EFAULT = -14`, `ENODEV = -19`, `EINVAL = -22`,
`ENOSYS = -38`. The AINA-FS syscalls (19–26, 29–30) additionally use `ENOENT = -2`,
`EIO = -5`, `EEXIST = -17`, `ENOTDIR = -20`,
`EISDIR = -21` and `EMFILE = -24`.
`write` to fd 1 or 2 goes to the UART and keeps the legacy NUL-terminated stop
so the shell's string helpers behave as before.

### User-pointer validation

`user_range_ok(ptr, len)` accepts `[ptr, ptr+len)` only if it lies entirely in
`0x4000000000..0x40200000`, with wrap-around rejected. Because the whole window
is mapped as one block, every address in range is valid, so the check is
complete rather than best-effort. `copy_from_user` / `copy_to_user` use the same
check and return `-EFAULT`.

The important case is the *kernel* pointer: `write(1, 0x40080000, 4)` returns
`-EFAULT` without touching the address, so the kernel never faults on user
input. An address one past the window (`0x40200000`) is rejected the same way.

## Acceptance evidence

`make el0elf` boots the `-DEL0_SELFTEST` image; `tests/unit/test_el0.sh` runs it
under QEMU virt (`timeout 6`, stdin `/dev/null`) and requires:

```
EL0: created user task 1 slab=0x0000000050200000
EL0-USER: hello from EL0
EL0-USER: EFAULT ok
EL0-USER: yield ok
EL0-USER: sleep ok
EL0-USER: probing kernel VA 0x40080000
EL0: killed task 1 ESR=0x000000009200000D FAR=0x0000000040080000
```

The embedded program also checks `getpid() != 0` and that two `time()` calls are
monotonic; a failure prints `EL0-USER: FAIL`. The final line is the isolation
proof: `ESR 0x9200000D` is a data abort from a lower EL (EC `0x24`, permission
fault level 1) at the kernel image address, and the kernel kills only that task.

The same test asserts the log contains no `undefined instruction`, unhandled
exception or kernel panic.

## Limits / next steps

- One fixed 2 MB slab per task, copied in by the kernel. No paging, no
  `mmap`, no on-demand stack growth. `kernel/exec/flat.S` (#52) fills the slab
  from a validated flat AINA binary; see `docs/hardware/flat-bin.md`.
- User text is writable and user data is executable: no W^X split yet.
- The kernel has no `TTBR1`; `TTBR0` carries both the kernel identity map and
  the current user window, at the cost of re-cloning 4 KB per task.
- Eight address-space slots (`USER_MAX_TASKS = 8`), matching the TCB array.
- `peek`/`poke` remain monitor placeholders and are not a driver interface.
- Hardware acceptance follows First Flash (#16); everything here is exercised
  on QEMU only.

## References

- `kernel/el0.S` — SVC/fault entry, EL0 self-test setup
- `kernel/syscall.S` — ABI, dispatch, pointer validation
- `hal/mmu_hal.S` — descriptor encodings, user tables
- `kernel/sched/sched.S` — `task_create_user`, `user_trampoline`, `TTBR0` switch
- `boot/vectors.S` — slots 8/9
- `user/el0test.S` — the acceptance program
- `docs/hardware/flat-bin.md` — the flat executable format and loader (#52)
- `docs/hardware/init.md` — init as PID 1, supervision syscalls 15–30 (#53)
- `docs/archive/PLAN-2026-11-28.md` §3.5 (memory map), §3.6 (syscall ABI)
