# Building AINAOS: A Bare-Metal AArch64 OS on MediaTek MT6795 (#73)

## Introduction
AINAOS is an experimental, pure-assembly operating system written from scratch for ARMv8-A (AArch64), targeting off-the-shelf smartphone hardware such as the BLU Pure XL (MediaTek MT6795). Rather than adapting a heavy Linux distribution or Android kernel, AINAOS explores how far a lean, microkernel-style architecture can go directly on bare metal.

## 1. Ground Truth & Hardware Discovery
Bringing up AINAOS started with rigorous hardware inspection:
- **SoC:** MediaTek MT6795 (Helio X10, octa-core Cortex-A53).
- **Display:** Samsung S6E3HA0 WQHD AMOLED panel (`gn_smd_s6e3ha0_wqhd`, 1440x2560, DSI command mode).
- **Storage:** eMMC with GUID Partition Table (GPT) managed via MSDC0 (`0x11230000`).

## 2. Boot Chain & Stage-2 Caching
To achieve rapid iteration without risking wear or bricking via constant partition flashing:
- **Stage 1:** A lightweight bootloader entry point (`boot/start.S`) running at EL1.
- **Stage 2:** The OS payload is loaded from the `cache` partition, CRC-verified, and executed with fallback paths.
- **Logging:** Persistent execution logging is maintained in the `expdb` partition (`mmcblk0p13`).

## 3. The QEMU Virtualization Core
To decouple OS development from physical hardware, AINAOS features a dual-target architecture:
- `PLATFORM=qemu` runs the complete scheduler, virtual filesystem (AINA-FS), userland tasks, and NEON AI inference engine in QEMU (`qemu-system-aarch64 -M virt`).
- `PLATFORM=mt6795` adapts the exact same binaries to silicon.

## Conclusion
Through disciplined test-driven design (39/39 passing unit test suites), AINAOS proves that building a modern, responsive embedded OS and AI agent runtime from raw assembly is entirely achievable.
