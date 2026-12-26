# AINAOS Evidence Index

## Purpose
This directory indexes all evidence files used in the AINAOS documentation consolidation effort. It contains:

- **Phase 0**: Initial investigations (01, 02, 03) with SHA256SUMS, capture logs, and device truth.
- **Boot-chain-hashes**: Verified boot image hashes and kernel/ramdisk sizes.
- **Device-backup-manifest**: Manifest for the 2026-11-30 device backup (ADB root dd + nvram tar).
- **Stock-runtime**: Runtime truth captures (cmdline.txt, version.txt, meminfo.txt, etc.) with redacted serials and IMSI.

## Contents

### Phase 0 Investigations
- **01**: Initial investigation (investigation-01) — SHA256SUMS mismatches, DTS missing newline.
- **02**: Refined investigation (investigation-02) — DTB hash verified, DTS needs trailing newline, missing `investigation-02.log`.
- **03**: Final verification (investigation-03) — SHA references external `lk.bin` only.

### Boot-chain-hashes.txt
Verified boot image hashes and sizes:

| sha256 | bytes | file | contents |
|---|---|---|---|
| cf2b71c189bdff37da6a46dc9f115481b950142946069fe3f292627e8b2e47e4 | 16777216 | boot.img | device boot, Magisk-patched (restores root) |
| d794bf1d79ea4a388479be4a15c98dd769ad5885d838d463f973cce252d2171f | 4194304 | boot0.img | eMMC boot0 - contains the preloader at offset 2560 |
| bb9f8df61474d25e71fa00722318cd387396ca1736605e1248821cc0de3d3af8 | 4194304 | boot1.img | eMMC boot1 (empty on this device) |
| 30308540069d3d02e6c60e0e04ae7a0807c3a73a3ca5e3b0d2e57c78ac849971 | 49844 | data-nvram.tar.gz | `/data/nvram` incl. `md/NVRAM/NVD_IMEI/MP0B_001` (IMEI) and CALIBRAT |

### Device-backup-manifest.txt
- Captured 2026-11-30 over USB ADB as root (Magisk).
- Method: read-only `dd` from `/dev/block/...` + `tar` of `/data/nvram`.
- No partition was written; boot chain untouched.
- Second copy: `%USERPROFILE%\AINAOS-nvram-second-copy\` holds nvram, protect1, protect2 and seccfg (SHA-256 identical).
- Integrity: MD5 identical device-side and PC-side for all 16 GPT partitions.

### Stock-runtime
Runtime truth captures from the running BLU Pure XL on 2026-12-03 (Magisk). All serials and IMSI are redacted in logs.

- **cmdline.txt**: Full cmdline with redacted serial (`androidboot.serialno=<redacted-serial>`).
- **version.txt**: Kernel version `3.10.72+ #1 SMP PREEMPT Wed Aug 17 20:54:26 CST 2016 aarch64`.
- **meminfo.txt**: `MemTotal` 2,775,776 kB (2.647 GiB).
- **iomem.txt**: System RAM region sizes.

## Safety Rules
- **Never commit** serial numbers, IMEI, NVRAM blobs, or host paths.
- **Local-only stores**: `backups/`, `reference/`, `device-snapshot/`, `STUFF/` are ignored by git.
- **DTB files** (`.dtb`) are binary and ignored; keep local copies only.
- **Evidence files** are for documentation purposes only; never commit raw IMEI values.

## Indexing
- All evidence files are linked from `docs/README.md` and `docs/STATUS.md`.
- Paths in evidence are relative to the repository root.
- Phase 0 investigations are the only active evidence; older archives are in `docs/archive/`.