# Toolchain

Pinned build environment for AINAOS. Verified on 2026-11-28 with WSL2
Ubuntu 22.04 (x86_64 host, AArch64 cross target).

## Install

```bash
sudo apt update
sudo apt install -y --no-install-recommends \
  build-essential \
  gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu \
  qemu-system-arm qemu-system-data ipxe-qemu \
  device-tree-compiler \
  android-sdk-libsparse-utils abootimg \
  python3-pip lz4 xxd
```

`ipxe-qemu` is needed for `/usr/lib/ipxe/qemu/efi-virtio.rom`. Without it,
QEMU fails with `failed to find romfile "efi-virtio.rom"` when a default NIC
is present. Bare-metal tests can also pass `-nic none`.

## Versions

| Tool | Version |
|---|---|
| `aarch64-linux-gnu-gcc` | 11.4.0 (Ubuntu 11.4.0-1ubuntu1~22.04.3) |
| `aarch64-linux-gnu-ld` | GNU ld 2.38 |
| `qemu-system-aarch64` | 6.2.0 (Debian 1:6.2+dfsg-2ubuntu6.31) |
| `dtc` | 1.6.1 |
| `mkbootimg` | present |
| `unpackbootimg` | present |
| `simg2img` | present (`android-sdk-libsparse-utils`) |
| `abootimg` | present |

## Smoke test

```bash
bash tests/toolchain/run.sh
```

Expected tail:

```
AINAOS toolchain OK
qemu exit: 124 (124 = timeout, expected)
RESULT: PASS
```

## Two build gotchas

1. **Link as a static, non-PIE ELF.** GCC defaults to PIE on Ubuntu, which
   emits a `PT_INTERP` and a load segment at address 0. QEMU's generated DTB
   overlaps it and the kernel refuses to start. Use:

   ```bash
   -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none
   ```

2. **Disable the default NIC for bare-metal tests.** `-nic none` avoids the
   option ROM path entirely and makes QEMU startup deterministic.

## Bare-metal QEMU invocation

```bash
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
  -nographic -nic none -kernel hello.elf
```

The `virt` machine provides:

| Device | Address |
|---|---|
| RAM | `0x40000000` |
| PL011 UART | `0x09000000` |
| GIC distributor | `0x08000000` |
| GIC CPU interface | `0x08010000` |
| Generic timer | `CNTFRQ_EL0` / `CNTP_*` |

This is the test HAL described in `docs/archive/PLAN-2026-11-28.md` §3.4. It cannot test MT6795
drivers, but it exercises the portable kernel.
