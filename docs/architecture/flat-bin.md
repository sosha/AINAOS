# Flat AINA binaries and the loader (AINAOS)

Issue #52 [P6-02]. Status: implemented and tested under QEMU (`make execelf`,
`tests/unit/test_flat.sh`). This is the executable format the kernel uses
before an ELF64 loader exists.

## Scope

`kernel/exec/flat.S` turns a self-contained image into a running EL0 process:

- validates a 32-byte header (magic, version, sizes, entry, CRC-32) **before**
  creating anything;
- creates a task through #51's `task_create_user`, which maps a private 2 MB
  slab at `0x0000004000000000`;
- copies text+data into the slab and zeroes bss;
- builds `argc`/`argv`/`envp` on the initial user stack;
- leaves the task `READY`; the caller yields and the process runs.

The format follows `docs/archive/PLAN-2026-11-28.md` §3.6 (magic, version, entry, text/data/bss sizes,
CRC32) and is deliberately minimal: flat, statically linked, no relocations, no
dynamic linker.

## File format

All fields are little-endian.

| Offset | Size | Field | Meaning |
|---|---|---|---|
| 0 | 4 | `magic` | `0x414E4941`, i.e. bytes `41 49 4E 41` = `AINA` |
| 4 | 4 | `version` | `1` |
| 8 | 8 | `entry` | absolute user VA of the first instruction |
| 16 | 4 | `text_size` | code + read-only data + padding, bytes |
| 20 | 4 | `data_size` | initialised writable data + padding, bytes |
| 24 | 4 | `bss_size` | zero-initialised data, bytes |
| 28 | 4 | `crc32` | CRC-32/ISO-HDLC of the `text+data` payload |
| 32 | … | payload | `text_size + data_size` bytes |

`bss` is not stored. The loader maps the slab and zeroes `bss_size` bytes
directly after the payload.

### CRC-32

Standard CRC-32/ISO-HDLC, the same value as `zlib.crc32()`: initial value
`0xFFFFFFFF`, reflected polynomial `0xEDB88320`, final XOR `0xFFFFFFFF`, over
exactly `text_size + data_size` bytes (the header and bss are not covered).

Test vector: the ASCII string `123456789` gives `0xCBF43926`. The kernel
implementation and `tools/mkainabin.py` agree on this value; the loader test
relies on that agreement.

## Payload and slab layout

The image is linked at the fixed user window, so it can be copied verbatim:

```
user VA 0x0000004000000000 + off   ->   PA 0x50000000 + id*2 MB + off
```

| Offset in slab | Contents |
|---|---|
| `+0` | `text` (`text_size` bytes) |
| `+text_size` | `data` (`data_size` bytes) |
| `+text_size+data_size` | `bss` (`bss_size` bytes, zeroed by the loader) |
| `+0x1FFF80` | initial stack block (`SP_EL0` points here) |
| `+0x1FFFC0` | `argv[0]` string, NUL terminated |

The top 128 KB of the 2 MB slab is reserved for the initial stack, so
`text + data + bss` must be at most `0x1E0000` bytes. The loader rejects larger
images instead of overlapping the stack.

## Loader validation order

`flat_exec(image, image_len, kernel_stack_top, argv0)` checks, in this order:

1. `image_len >= 32`.
2. magic and version.
3. `text_size != 0`.
4. `text + data` fits in `image_len - 32` (a truncated file is rejected).
5. `text + data + bss <= 0x1E0000`.
6. `entry` lies in `[base, base + text_size)`.
7. `argv0` fits the 64-byte slot (at most 61 characters).
8. stored CRC equals the computed CRC over the payload.

Only after all checks pass does it call `task_create_user`. A malformed or
corrupted image therefore never creates a task, never touches a slab and cannot
leave a half-built process behind.

Then, in order: copy payload → zero the rest of the slab (bss, padding and the
stack area, so a recycled slab cannot leak an earlier process's data) →
`dsb ish`/`ic iallu`/`dsb ish`/`isb` → copy `argv[0]` → write the stack block →
`dsb ish` → log and return the task id. The task is `READY` but cannot run until
the caller yields, and the IRQ handler never schedules (issue #96), so filling
the slab after task creation is safe.

## Initial process state

At `_start`:

- `SP_EL0` points at the stack block.
- `[sp + 0] = argc = 1`
- `[sp + 8] = argv[0]` (user VA of the string at slab+`0x1FFFC0`)
- `[sp + 16] = NULL` (argv terminator)
- `[sp + 24] = NULL` (empty envp)
- other registers are unspecified; programs must not rely on them.
- EL0, IRQs enabled; `exit` is syscall 0.

This mirrors the AArch64 process-start convention closely enough that a
freestanding `_start` can read `argc`/`argv`/`envp` from the stack without a
libc.

## Errors

| Code | Value | Cause |
|---|---|---|
| `-ENOEXEC` | -8 | bad magic/version/size/entry, or CRC mismatch |
| `-EINVAL` | -22 | `argv[0]` longer than 61 characters |
| `-ENOMEM` | -12 | no free TCB slot or user page table |

Rejections are logged as `EXEC: rejected <reason>` and a successful load logs
`EXEC: loaded task <id> entry=… text=… data=… bss=…`.

## Building an image

User programs are ordinary assembly linked at the fixed window with
`user/flat.ld`, then wrapped:

```console
$ aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie \
    -Wl,--build-id=none -DFLAT_USER_BUILD -T user/flat.ld \
    -o build/flat_hello.elf user/flat_hello.S
$ python3 tools/mkainabin.py --elf build/flat_hello.elf \
    --out build/flat_hello.aina
mkainabin: build/flat_hello.aina: entry=0x4000000000 text=416 data=32 bss=16 crc=0xfc1a0180 (480 bytes)
$ python3 tools/mkainabin.py --verify build/flat_hello.aina
mkainabin: build/flat_hello.aina: OK entry=0x4000000000 text=416 data=32 bss=16 crc=0xfc1a0180
```

The linker script must export `__image_start`, `__data_start`, `__bss_start`,
`__bss_end` and `_start`; `tools/mkainabin.py` derives the header from them and
uses `objcopy -O binary` for the payload.

`make execelf` builds the acceptance image. It embeds the generated image with
`.incbin` (`user/exec_blob.S`), so no binary blob is committed.

## Acceptance evidence

`tests/unit/test_flat.sh` runs the QEMU virt image and requires, in order:

```
EXEC: rejected crc
EXEC: self-test: bad CRC rejected
EXEC: loaded task 1 entry=0x0000004000000000 text=416 data=32 bss=16
FLAT-USER: hello from flat binary
FLAT-USER: argc=1 envp=NULL
FLAT-USER: argv0=hello.aina
FLAT-USER: data segment ok
FLAT-USER: PASS
```

The test also runs `mkainabin.py --verify` on the good image and on a copy with
one flipped payload byte (must fail), and asserts the rejection line precedes
the successful load. The kernel must not panic or take an unhandled fault.

The embedded program also verifies that `.bss` is zero on entry and writes to it,
that `argc == 1`, `envp[0] == NULL`, and that a string placed in `.data` was
copied (initialised data works).

## Limits / next steps

- Link address is fixed at `0x4000000000`; there is no relocation support.
- One `argv[0]` and an empty environment. No auxiliary vector.
- One 2 MB slab per process including the stack; at most 8 address spaces.
- The image is embedded in the kernel for now. Reading it from AINA-FS is
  #34/#53; exit status delivery and reaping are #53/#57.
- No W^X separation: text and data share the slab and the RWX block.
- `peek`/`poke` remain placeholders.

## References

- `kernel/exec/flat.S` — loader, CRC-32, self-test
- `tools/mkainabin.py` — builder/verifier
- `user/flat.ld`, `user/flat_hello.S` — user link script and test program
- `docs/hardware/el0.md` — address space, syscall ABI, `task_create_user`
- `docs/archive/PLAN-2026-11-28.md` §3.6
