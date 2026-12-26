# Threat Model (Issue #71)

## Overview

AINAOS is a research-oriented AArch64 bare-metal runtime. This document states
**what is and is not protected** under the current implementation, so claims stay
accurate to the code.

## Assets

| Asset | Description |
|-------|-------------|
| **Kernel memory** | EL1 code/data/services; protected from EL0 by MMU + EL1/EL0 isolation |
| **eMMC storage** | GPT-partitioned, expdb event log; writable only from EL1 |
| **Frame buffer** | Dashboard at 1440×2560 RGBA8888; shared memory (0x48000000) |
| **IMEI/NVRAM** | Device-irreplaceable blobs; **never committed**; backup in `[redacted-host-path]` |

## Trust boundaries

- **EL0 ↔ EL1**: User tasks run at EL0; syscalls are the only entry point to
  the kernel. The EL0 isolation test (`EL0: isolation ok`) demonstrates that
  an EL0 load from a kernel address raises a data abort and the task is killed.
- **UART ↔ kernel**: Serial console is trusted; output is not encrypted.
- **eMMC ↔ kernel**: Storage is untrusted input; size checks guard the expdb log.
- **Host ↔ guest (QEMU)**: Guest is untrusted with file system access; host
  controls image lifecycle. Lua tooling is Python/AArch64 only, never C.

## What is protected

- **Kernel memory from user tasks**: EL0 tasks cannot read/write EL1 memory.
  Violations raise data aborts, mark the task EXITED, and switch away — the
  kernel does not panic in this path (see `kernel/el0.S`).
- **eMMC integrity**: `expdb_log_str` uses a reentrancy guard and returns
  -ENODEV/-EBUSY gracefully; it never takes the system down on storage errors.
- **Panic observability**: Coded panic blinks (P01–P08) expose the failure class
  even when the UART/display are dead, without disclosing sensitive data.

## What is NOT protected

- **Physical device access**: The Blu device has an unlocked bootloader; any
  holder of the device + `fastboot`/`adb` can reflash or read partitions.
  **There is no remote attestation. Do not claim otherwise.**
- **Boot integrity**: No secure/measured boot is enforced by AINAOS today.
  TrustZone *could* add a secure boot chain later, but AINAOS does not claim
  it now; see "Future work" below.
- **Network**: AINAOS makes no network calls in the current build. Claims
  must match this; adding networking would require continuous audit.
- **Side channels / JTAG**: Out of scope for the current architecture; no
  guarantees are made against physical probes, JTAG, or cold-boot attacks.

## Countermeasures implemented today

| Countermeasure | Where |
|----------------|-------|
| EL0/EL1 memory isolation | MMU 1GB blocks, Normal WB RAM, Device MMIO (`kernel/el0.S`) |
| Exception classification | ESR-based panic codes, never leaks kernel addresses to EL0 |
| Guarded storage log | `expdb_log_str` reentrancy guard, bounded writes |
| Reproducible builds | `make test` + `make PLATFORM=mt6795 test`; QEMU image hashed in `docs/hardware/boot-chain-hashes.txt` |
| Signed release hashes | `sha256sum build/*.elf` is documented in `docs/operations/build.md` |

## Future work (not claimed today)

- **TrustZone integration**: The MT6795 SoC supports TrustZone; a secure
  world could host key storage and device attestation. This is **not**
  implemented or claimed today. The checklist in `docs/flash-checklist.md`
  documents the fastboot path without relying on attestation.
- **Signed releases**: `docs/operations/build.md` documents how to hash the ELF;
  full reproducible-build verification is a release task, not a CI gate today.
- **Network stack**: Any future networking must be treated as untrusted
  input to the kernel, with fuzzing and the same ESR-classified panic codes.

## Claims

Claims in the README, docs, and pitches must match the code. If a feature
is not implemented (attestation, networking, secure boot), **do not claim
it**. The checklist and verification steps in `docs/flash-checklist.md` are
the authoritative source for what is actually flashed and restored.
