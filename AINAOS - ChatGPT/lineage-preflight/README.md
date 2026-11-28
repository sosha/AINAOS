# BLU Pure XL: LineageOS 14.1 preparation

Status: preflight only. No ROM has been compiled, boot-tested or approved for flashing.

## First action

Run Collect-PureXL.ps1 in PowerShell 7 on the computer where ADB works. Keep the phone booted into Android and USB debugging authorized. The default ADB path and serial match this session. The script verifies the device identity, reads hardware/partition information and saves a dated ZIP beside the script. It does not invoke root, reboot, flash or read personal partition contents. Inspect the output before sharing it.

Missing Android 5.1 commands/files are expected and retained in the report. Do not use inferred partition numbers. A separate, verified backup is still required before any flash.

Also run `wsl --list --verbose` in your own PowerShell and provide the output. The agent's execution environment returned Wsl/E_ACCESSDENIED; that does not establish whether your normal Windows session has a usable Linux installation.

## Verified baseline, 2026-11-04

- Device: BLU_PURE_XL, MT6795, ARM64, Android 5.1, BLU_P0010UU_V19_GENERIC.
- Kernel: 3.10.72+, built 2016-08-17.
- Existing V19 boot.emmc.win: 16 MiB; MD5 68e6e33af00066f34dcc695030384299 agrees with its adjacent checksum file. This checks consistency, not authenticity or successful restoration.
- Boot header: kernel 0x40080000, ramdisk 0x44000000, second 0x40f00000, tags 0x4e000000, page size 2048. Cmdline: bootopt=64S3,32N2,64N2.
- Stock kernel contains gn_smd_s6e3ha0_wqhd. Upstream nougat x2xtreme_defconfig selects r63419_wqhd_truly_phantom_2k_cmd_ok. Driver identification by string is evidence, not a complete panel probe.
- V16 BLU firmware scatter: boot/recovery 0x1000000, system 0xb3800000, NVRAM 0x500000. Must compare against the live V19 partition map.
- Local blu-xl/stock scatter instead declares a 4 GiB system partition: do not use it for flashing.
- Local root documentation incorrectly calls a 0xE9000000-byte readback a full 64 GB dump. It is 3.640625 GiB.
- Stock backup folder inspected contains V19 boot and recovery, not a complete device-specific restore set. A separate Blu_Pure_XL_Stock_Rom.zip contains system.img and boot.img; its firmware version has not been established.

## Build gate and implementation order

1. Get the live read-only report. Verify partition names/sizes against firmware and recovery; identify missing calibration backups without publishing identifiers or NVRAM contents.
2. Verify a Linux build host and free disk/RAM before downloading the full Android source. No host has yet been validated. Do not install an arbitrary modern Java/toolchain and assume it works with Android 7.1.
3. Acquire pinned device/common/kernel/vendor sources; verify licenses and all dependencies. The supplied upstream excerpts and patch are review material, not a complete Android source checkout.
4. Apply deterministic makefile repairs. Resolve vendor dependency using the BLU V19 firmware, rather than guessing that Allview binaries match.
5. Unpack and compare stock init/fstab/ueventd configuration. Prepare an Android 7.1 ramdisk using the actual partition map. Do not substitute the stock Android 5.1 ramdisk wholesale.
6. Evaluate the stock kernel's Binder, SELinux, namespaces/seccomp and graphics ABI against the selected Android 7.1 userspace. A stock-kernel build is an experiment, not a proven solution. Keep kernel module versions matched.
7. If source rebuild is required, locate the exact panel driver and board configuration first. Upstream Allview panel selection is not acceptable for this BLU by assumption.
8. Integrate BLU graphics/HWC/gralloc, connectivity, audio and RIL libraries; diagnose ABI failures with logs and add only justified shims. Camera support remains unfinished (upstream USE_CAMERA_STUB=true).
9. Build boot/system images and inspect header addresses, image sizes, installer assertions and write targets before considering a flash. Preserve preloader, bootloader and calibration partitions.
10. First device milestone: boots, ADB, screen/touch, storage. Then Wi-Fi/audio/cellular and finally camera/fingerprint/sensors. A successful compile is not a successful port.

## Source references

- https://github.com/MTK-Dev/android_device_blu_purexl/tree/cm-14.1
- https://github.com/MTK-Dev/android_device_mediatek_mt6795-common/tree/cm-14.1
- https://github.com/MTK-Dev/android_kernel_allview_x2xtreme/tree/nougat
- https://sourceforge.net/projects/lineageos-purexl/files/lineage-14.1/

## Known repairs versus unresolved items

The review patch fixes the common product makefile filename, the audio-policy destination's leading slash, and removes the empty ramdisk placeholder assignment. It does NOT supply the missing ramdisk, enable a camera, change the kernel or claim that vendor blobs are compatible.

cm.dependencies has a duplicated repository key (`cm-14.1` where revision was apparently intended), a suspicious android/vendor/mtk target, and no matching declaration for vendor/allview/x2xtreme inherited by device.mk. Preserve the original for review; do not invent a replacement dependency until repository existence and contents are verified.
