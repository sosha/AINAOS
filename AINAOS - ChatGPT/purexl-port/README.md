# Pure XL LineageOS 14.1 port — first development checkpoint

This is a small port workspace, not a ROM or complete Android device tree. Do not flash its configuration fragments. No boot or system image has been built or tested.

## Work completed

- Added a bounds-checked legacy Android boot inspector with gzip CRC/length validation, MediaTek wrapper recognition, safe CPIO configuration extraction and optional embedded kernel configuration recovery. It preserves the complete kernel payload, including appended device-tree bytes.
- Successfully inspected the matching V19 boot backup: 43 CPIO entries, 18 configuration files, kernel 3.10.72+, 2048-byte pages. No embedded IKCONFIG was found.
- The backup's init.rc has no Magisk string matches, unlike the live capture. This is a cleaner reference, not a claim of cryptographic factory authenticity.
- Recorded verified boot addresses, partition sizes and recovery path corrections in config/. Footer encryption replaces the nonexistent Allview metadata partition reference.
- Added a software-only ADB collection script for the graphics libraries and their dependency directories. It checks phone model/build and hashes downloaded files. No root, reboot or partition writes.

## Next task: graphics ABI audit

Run Collect-Graphics.ps1 from PowerShell 7 while the V19 phone is connected and authorized. It copies /system/lib, /system/lib64, /system/vendor and /system/build.prop into a new private/ directory. This may take several minutes and uses far less storage than an Android source checkout, but exact size depends on the firmware. Leave the files local for ELF dependency inspection; they are proprietary and are not included in this source package.

Next inspect the PowerVR gralloc, EGL and HWC libraries and pvrsrvctl: ELF class/machine, DT_NEEDED dependencies and undefined symbols. Compare with Android 7.1 bionic/framework libraries before proposing shims. The stock kernel may still be incompatible with Nougat; preserving it is an experiment, not a guarantee.

## Boot inspection

Requires Node.js 18+; no third-party packages:

    node tools/inspect-boot.cjs PATH_TO_BOOT_IMAGE NEW_OUTPUT_DIRECTORY

The original boot image is opened read-only. Outputs include kernel-payload.bin and ramdisk-reference/; keep those in artifacts/, outside Git and public uploads. SHA256 of the inspected V19 image: 306a066f718d9b6bc24e21ed6864a1a909cf5fd6d6e3137d8fef0ba617e50f39.

## Integration decisions

- Use Android 7.1's core init, zygote and environment configuration; do not copy the Android 5.1 BOOTCLASSPATH or Magisk services.
- Port only necessary MT6795 services/actions after auditing syntax and SELinux domains. Stock contains filesystem-altering actions (tune2fs, protect-partition autoformat) that must not be copied blindly.
- The stock panel string is gn_smd_s6e3ha0_wqhd; touchscreen is synaptics_dsx_i2c; fingerprint input is fpc1020. Allview's R63419/Goodix kernel is not a drop-in replacement.
- Partition namespace: /dev/block/platform/mtk-msdc.0/by-name/. No extra 11230000.MSDC0 component.
- Keep bootloader/preloader/calibration data untouched. Verified calibration backups are still required before device testing.
- Existing makefile fixes remain in ../lineage-preflight; they repair only a few deterministic upstream errors. They do not solve ramdisk/vendor integration.

## Validation limits

Boot parsing and configuration checks were performed locally. The collection script is syntax-checked but must run in the user's Windows session because the agent cannot reach that session's ADB server. Full build, ABI compatibility, recovery decryption, SELinux and physical-device boot remain untested.
