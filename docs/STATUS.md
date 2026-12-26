# AINAOS Status — Capabilities, Gaps & Blockers

## Capability Matrix

| Area | Capability | Status | Evidence / Docs |
|---|---|---|---|
| Boot chain | Android boot image v0 header + payload @ `0x40080000` | Verified against `backups/stock-20261130/boot.img` | `docs/hardware/truth/boot-entry.md`, `docs/operations/build.md` |
| Boot chain | LK disassembly contract (entry, header, load addrs) | Documented | `docs/hardware/truth/lk-notes.md` |
| Kernel | Init, shell, panic, faults, scheduler, SMP, threads | Implemented (QEMU-verified) | `docs/architecture/{init,shell,panic,faults,scheduler,smp,threads}.md` |
| Memory | Page tables, flat binary VA layout, memory map | Documented | `docs/architecture/flat-bin.md`, `docs/hardware/truth/MEMORY_MAP.md` |
| FS | AINA-FS read/write, recovery, overlay | Implemented | `docs/architecture/{ainafs,ainafs-recovery}.md` |
| GUI | WP7 Metro, Lumen HOME screen 6 (default), START screen 5 | Active spec | `docs/gui/spec.md`, `docs/gui/screens.md`, `docs/gui/toolkit.md` |
| LLM | Benchmark numbers, assembly reuse, harness research | Research notes | `docs/llm/benchmark.md`, `docs/research/` |
| Build | `make check` (no-c, no-blobs), QEMU/MT6795 builds, bootimg | Passing (WSL) | `docs/operations/build.md`, `docs/operations/toolchain.md` |
| CI | GitHub Actions: QEMU build, MT6795 build, tests, size checks | Active | `.github/workflows/ci.yml` |
| Docs | Single `docs/` tree with archive, ADRs, evidence index | Consolidated (this issue) | `docs/README.md`, `docs/decisions/` |

## Current Blockers (open issues)

| Issue | Title | Impact |
|---|---|---|
| #248 | **Build gap**: main does not assemble — duplicate labels (`kernel/cap.S`, `boot/start.S`), 3 undefined font symbols | Blocks clean `make build`; `make check` passes |
| #249 | Merge audit `ac0680e` half-reverted main, left boot debug scaffolding in MT6795 path | Correctness of boot path |
| #250 | MemSvc `memwipe`/memsvc mailbox addresses differ (`0x58800000` vs `0x58400000`) | LLM memory service |
| #251 | Deleted text-stack tests; libschrift reference CRCs not reproducible | Test coverage |
| #252 | Legal attribution: libschrift (ISC) + embedded Segoe UI subset | Compliance |
| #253 | Framed PUSH/PULL/LIST exists only in MUSB data plane — unreachable on active MU3D controller | USB bulk protocol |
| #254 | MUSB stack fake-register verified only; no boot hook — pick product controller | USB bring-up |
| #255 | Silicon acceptance backlog: vibrator, AUXADC battery, buddy/slab on device, repeated poweroff/reboot | Hardware validation |

## Known Documentation Contradictions Resolved

- `docs/gui/screens.md` stale pre-Lumen "boot default remains Diagnostics" → replaced with Lumen HOME screen 6.
- `docs/safety.md` `frp` partition reference and unsafe TWRP candidate → corrected (no-frp; no d802).
- `docs/operations/build.md` source discovery omitted `hal/` and `gui/` → updated.
- Old `docs/evidence/phase0/` path references → redirected to `docs/evidence/phase0/`.
- Serial number redacted in tracked docs (this consolidation).

## Verification Commands

```bash
# Link check (from repo root)
python3 tools/check_docs_links.py

# Build checks (WSL)
make check          # check-no-c: OK, check-no-blobs: OK
make test           # unit test suite
make PLATFORM=qemu build
make PLATFORM=mt6795 build
make size
```

> Note: local Windows Python is `C:\Users\user\AppData\Local\Python\bin\python.exe`; the PATH `python`/`python3` stubs are Windows Store placeholders. CI uses `python3`.