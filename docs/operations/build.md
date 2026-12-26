# Build — AINAOS Top-Level Build System

The runtime is AArch64 assembly only. Python is tooling only. `make` is the
single entry point; see `docs/toolchain.md` for the pinned environment.

## Targets

| Target | What it does |
|---|---|
| `all` | (default) build the full runtime payload |
| `build` | Link `build/ainaos.$(PLATFORM).elf` and emit `build/ainaos.$(PLATFORM).bin` |
| `qemu` | Build and run under `qemu-system-aarch64 -M virt -nographic` (smoke test if no payload) |
| `bootimg` | Package `build/boot.img` with the classic Android boot header |
| `stage2` | Link stage-2 payload at the stage-2 load address (`tools/stage2.py`) |
| `stage2full` | Full-kernel stage-2 image (`$(S2FULL_FLAT)`) |
| `check` | `check-no-c` + `check-no-blob` gates |
| `check-no-c` | Fails if `.c`/`.h` appears in the runtime |
| `check-no-blobs` | Fails if a binary blob is tracked by git |
| `test` | Gates, toolchain smoke test, and `tests/unit/*.sh` |
| `size` | Enforce size budgets |
| `clean` | Remove `build/` |
| `kernshell` | Build kernel shell image |
| `kshellimg` | Build kshell image |
| `fbhello` | Build fbhello ELF |
| `llmelf` / `llmfself` | LLM flat binary |
| `resetself` | Build reset-hal test ELF |
| `el0elf` / `el0expdbelf` | EL0 build variants |
| `pwrshell`, `soakelf`, `timer-soak` | Specialized test images |
| `preemptelf`, `smpelf`, `smp s` | Scheduler / SMP variants |
| `typeaheadelf`, `usbself` | Auxiliary payloads |
| `help` | Print usage help |

Source discovery: `make` finds every `*.S` and `*.s` under the
**RUNTIME_DIRS** (`boot`, `kernel`, `drivers`, `fs`, `user`, `platform`, `gui`,
`hal`). Adding a file is enough; there is no list to maintain. The link is
driven by `boot/linker.ld`, which places the image at `0x40080000` and
discards note/comment sections.

The image is linked as a static, non-PIE ELF with a single load region. This
avoids the address-0 segment that collides with QEMU's DTB.

## Size budgets

| Artifact | Limit | Rationale |
|---|---|---|
| `build/ainaos.bin` | 8 MiB | Initial full payload incl. in-RAM userland |
| `build/boot.img` | 16 MiB | `boot` partition size |
| stage2 / stage2full | varies | Depends on payload |
| `build/$(TARGET).elf` | varies | Depends on payload |

`make size` skips artifacts that do not exist yet, so it is safe during
bring-up. It fails the build when a real artifact exceeds its budget.

## Gates

**No C.** `tools/check_docs_links.py` (and `tools/check_no_c.sh` for CI)
scans the runtime directories for `.c`, `.h`, `.cc`, `.cpp`. A violation
fails CI.

**No blobs.** `tools/check_no_blobs.sh` inspects `git ls-files` for
`.bin`, `.img`, `.so`, `.apk`, `.zip`, `.ko`, `.elf`, `.dtb`, `.jar`, `.o`,
`.a`. Firmware stays in `STUFF/`, `reference/`, or the `blu-xl/` submodule,
all of which are outside the parent index.

Both gates have self-tests in CI: a deliberately added `.c` file and a
force-added `.bin` file must make the corresponding gate fail.

## CI

`.github/workflows/ci.yml` runs on Ubuntu 22.04:

1. Install the pinned toolchain (`python3`; the PATH `python`/`python3` stubs
   are Windows Store placeholders; CI uses `python3`).
2. `make check`
3. Gate self-tests (must fail as expected)
4. `make`
5. `make test` (includes the QEMU smoke test; each script reads from
   `/dev/null` to avoid console-pipe side effects)
6. `make size`

The `blu-xl/` submodule is not checked out in CI; nothing in the build needs it.

## QEMU output capture in tests

Every non-interactive `qemu-system-aarch64 ... -nographic` invocation in
`tests/` redirects stdin from `/dev/null`. `-nographic` muxes the QEMU monitor
onto stdio, so an inherited pipe (for example `make test 2>&1 | tee`) can
inject monitor key sequences and leave the serial capture empty on newer QEMU
(issues #95, #101). The `make test` loop also runs each script with
`</dev/null` as a backstop.

## Boot image layout

`tools/mkbootimg.py` writes the classic (header_version 0) Android boot image
that Little Kernel parses. The offsets were verified against the stock
`boot.img` read back from the device on 2026-11-30, so they are not guesses:

| Offset | Size | Field | Stock value |
|---|---|---|---|
| 0 | 8 | magic | `ANDROID!` |
| 8 | 4 | kernel_size | `0x0062BCDC` |
| 12 | 4 | kernel_addr | `0x40080000` |
| 16 | 4 | ramdisk_size | `0x00115207` |
| 20 | 4 | ramdisk_addr | `0x44000000` |
| 24 | 4 | second_size | `0` |
| 28 | 4 | second_addr | `0x40F00000` |
| 32 | 4 | tags_addr | `0x4E000000` |
| 36 | 4 | page_size | `2048` |
| 40 | 4 | header_version | `0` |
| 44 | 4 | os_version | `0` |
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

## Local artifact directories

Artifacts produced by `make` live under `build/` and are not tracked by git
(gitignored via `/build/`). Local verification may keep copies outside
git (e.g. `backups/stock-20261130/boot.img`), but never commit them.