# Build

The runtime is AArch64 assembly. Python is tooling only. `make` is the single
entry point; see `docs/toolchain.md` for the pinned environment.

## Targets

| Target | What it does |
|---|---|
| `make` | Runs the gates, then builds the payload if any `.S` sources exist |
| `make build` | Links `build/ainaos.elf` and emits `build/ainaos.bin` |
| `make qemu` | Builds and runs under `qemu-system-aarch64 -M virt` (smoke test if no payload) |
| `make bootimg` | Packages `build/boot.img` (needs `tools/mkbootimg.py`, issue #14) |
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

## Adding the first payload

Issue #11 adds `boot/start.S` with a `.text.boot` section and a `_start`
symbol. `make` then produces `build/ainaos.elf` and `build/ainaos.bin`
automatically. Issue #14 adds `tools/mkbootimg.py` and enables `make bootimg`.
