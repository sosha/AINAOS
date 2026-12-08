# Build

The runtime is AArch64 assembly. Python is tooling only. `make` is the single
entry point; see `docs/toolchain.md` for the pinned environment.

## Targets

| Target | What it does |
|---|---|
| `make` | Runs the gates, then builds the payload if any `.S` sources exist |
| `make build` | Links `build/ainaos.$(PLATFORM).elf` and emits `build/ainaos.$(PLATFORM).bin` |
| `make qemu` | Builds and runs under `qemu-system-aarch64 -M virt` (smoke test if no payload) |
| `make bootimg` | Packages `build/boot.img` with the classic Android header |
| `make test` | Gates, toolchain smoke test, and `tests/unit/*.sh` |
| `make size` | Enforces the size budgets |
| `make check` | No-C and no-blob gates |
| `make check-no-c` | Fails if `.c`/`.h` appears in the runtime |
| `make check-no-blobs` | Fails if a binary blob is tracked by git |
| `make clean` | Removes `build/` |

## Source discovery

`make` finds every `*.S` and `*.s` under `boot/`, `kernel/`, `drivers/`,
`fs/`, `user/`, and `platform/`. Adding a file is enough; there is no list to
maintain. The link is driven by `boot/linker.ld`, which places the image at
`0x40080000` and discards note/comment sections.

The image is linked as a static, non-PIE ELF with a single load region. This
avoids the address-0 segment that collides with QEMU's DTB.

## Size budgets

| Artifact | Limit | Rationale |
|---|---|---|
| `build/stage1.bin` | 1 MiB | Stage 1 must stay small and simple |
| `build/ainaos.bin` | 8 MiB | Initial full payload incl. in-RAM userland |
| `build/boot.img` | 16 MiB | `boot` partition size |

`make size` skips artifacts that do not exist yet, so it is safe during
bring-up. It fails the build when a real artifact exceeds its budget.

## Gates

**No C.** `tools/check_no_c.sh` scans the runtime directories for `.c`, `.h`,
`.cc`, `.cpp`. A violation fails CI.

**No blobs.** `tools/check_no_blobs.sh` inspects `git ls-files` for
`.bin`, `.img`, `.so`, `.apk`, `.zip`, `.ko`, `.elf`, `.dtb`, `.jar`, `.o`,
`.a`. Firmware stays in `STUFF/`, `reference/`, or the `blu-xl/` submodule,
all of which are outside the parent index.

Both gates have self-tests in CI: a deliberately added `.c` file and a
force-added `.bin` file must make the corresponding gate fail.

## CI

`.github/workflows/ci.yml` runs on Ubuntu 22.04:

1. install the pinned toolchain,
2. `make check`,
3. gate self-tests (must fail as expected),
4. `make`,
5. `make test` (includes the QEMU smoke test),
6. `make size`.

The `blu-xl/` submodule is not checked out in CI; nothing in the build needs it.

## QEMU output capture in tests

Every non-interactive `qemu-system-aarch64 ... -nographic` invocation in
`tests/` redirects stdin from `/dev/null`. `-nographic` muxes the QEMU monitor
onto stdio, so an inherited pipe (for example CI's `make test 2>&1 | tee`) can
inject monitor key sequences and leave the serial capture empty on newer QEMU
(issues #95, #101). The `make test` loop also runs each script with
`</dev/null` as a backstop. Tests that deliberately type into the console open
their own pipe or FIFO instead (`test_boot_typeahead.sh`, `test_shell.sh`,
`test_shell_polled.sh`).

## Boot image layout

`tools/mkbootimg.py` writes the classic (header_version 0) Android boot image
that Little Kernel parses. The offsets were verified against the stock
`boot.img` read back from the device on 2026-11-30, so they are not guesses:

| Offset | Size | Field | Stock value |
|---|---|---|---|
| 0 | 8 | magic | `ANDROID!` |
| 8 | 4 | kernel_size | 0x0062BCDC |
| 12 | 4 | kernel_addr | `0x40080000` |
| 16 | 4 | ramdisk_size | 0x00115207 |
| 20 | 4 | ramdisk_addr | `0x44000000` |
| 24 | 4 | second_size | 0 |
| 28 | 4 | second_addr | `0x40F00000` |
| 32 | 4 | tags_addr | `0x4E000000` |
| 36 | 4 | page_size | 2048 |
| 40 | 4 | header_version | 0 |
| 44 | 4 | os_version | 0 |
| 48 | 16 | name | `1442407219` |
| 64 | 512 | cmdline | `bootopt=64S3,32N2,64N2` |
| 576 | 32 | id (SHA-1) | 20 bytes used |
| 608 | 1024 | extra_cmdline | zero |

The header occupies one 2048-byte page, followed by the kernel, ramdisk and
second stage, each padded to a page boundary. The packer re-parses its own
output and fails if any field is wrong; `tests/unit/test_mkbootimg.sh` checks
the same offsets in CI.

## Adding the first payload

Issue #11 adds `boot/start.S` with a `.text.boot` section and a `_start`
symbol. `make` then produces `build/ainaos.$(PLATFORM).elf` and
`build/ainaos.$(PLATFORM).bin` automatically for the current platform.
Issue #14 adds `tools/mkbootimg.py` and enables `make bootimg`.
