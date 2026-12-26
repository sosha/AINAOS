# Partition Map — BLU Pure XL (MT6795 / Helio X10)

## Source: Live Device Evidence (Investigation #1)

**by-name directory:** `/dev/block/platform/mtk-msdc.0/by-name/`  
**GPT source:** `fdisk -l /dev/block/mmcblk0` + `/proc/partitions` (18 entries, no frp)  
**Verification date:** 2026-12-18  

### 1. by-name Symlinks (Live, read-only)

| Symlink | Resolved Target | Block Device |
|---------|----------------|--------------|
| boot | /dev/block/mmcblk0p7 | mmcblk0p7 |
| recovery | /dev/block/mmcblk0p8 | mmcblk0p8 |
| lk | /dev/block/mmcblk0p6 | mmcblk0p6 |
| seccfg | /dev/block/mmcblk0p5 | mmcblk0p5 |
| proinfo | /dev/block/mmcblk0p1 | mmcblk0p1 |
| protect1 | /dev/block/mmcblk0p3 | mmcblk0p3 |
| protect2 | /dev/block/mmcblk0p4 | mmcblk0p4 |
| secro | /dev/block/mmcblk0p9 | mmcblk0p9 |
| para | /dev/block/mmcblk0p10 | mmcblk0p10 |
| logo | /dev/block/mmcblk0p11 | mmcblk0p11 |
| expdb | /dev/block/mmcblk0p12 | mmcblk0p12 |
| tee1 | /dev/block/mmcblk0p13 | mmcblk0p13 |
| tee2 | /dev/block/mmcblk0p14 | mmcblk0p14 |
| system | /dev/block/mmcblk0p15 | mmcblk0p15 |
| cache | /dev/block/mmcblk0p16 | mmcblk0p16 |
| userdata | /dev/block/mmcblk0p17 | mmcblk0p17 |
| flashinfo | /dev/block/mmcblk0p18 | mmcblk0p18 |
| nvram | /dev/block/mmcblk0p2 | mmcblk0p2 |

### 2. GPT Partition Table (Live)

| # | Name | Start (LBA) | End (LBA) | Sectors | Size (KiB) | Size (MB) | Block Device |
|---|------|-------------|-----------|---------|------------|-----------|--------------|
| 1 | proinfo | 1024 | 7167 | 6144 | 3,072 | 3.0 | mmcblk0p1 |
| 2 | nvram | 7168 | 17407 | 10240 | 5,120 | 5.0 | mmcblk0p2 |
| 3 | protect1 | 17408 | 37887 | 20480 | 10,240 | 10.0 | mmcblk0p3 |
| 4 | protect2 | 37888 | 58367 | 20480 | 10,240 | 10.0 | mmcblk0p4 |
| 5 | seccfg | 58368 | 58879 | 512 | 256 | 0.25 | mmcblk0p5 |
| 6 | lk | 58880 | 59647 | 768 | 384 | 0.38 | mmcblk0p6 |
| 7 | boot | 59648 | 92415 | 32768 | 16,384 | 16.0 | mmcblk0p7 |
| 8 | recovery | 92416 | 125183 | 32768 | 16,384 | 16.0 | mmcblk0p8 |
| 9 | secro | 125184 | 137471 | 12288 | 6,144 | 6.0 | mmcblk0p9 |
| 10 | para | 137472 | 138495 | 1024 | 512 | 0.5 | mmcblk0p10 |
| 11 | logo | 138496 | 154879 | 16384 | 8,192 | 8.0 | mmcblk0p11 |
| 12 | expdb | 156928 | 177407 | 20480 | 10,240 | 10.0 | mmcblk0p12 |
| 13 | tee1 | 177408 | 187647 | 10240 | 5,120 | 5.0 | mmcblk0p13 |
| 14 | tee2 | 187648 | 212991 | 25344 | 12,672 | 12.37 | mmcblk0p14 |
| 15 | system | 212992 | 6094847 | 5881856 | 2,940,928 | 2.87 | mmcblk0p15 |
| 16 | cache | 6094848 | 6963199 | 868352 | 434,176 | 424 | mmcblk0p16 |
| 17 | userdata | 6963200 | 122108927 | 115145728 | 57,572,864 | 56.3 | mmcblk0p17 |
| 18 | flashinfo | 122108928 | 122141695 | 32768 | 16,384 | 16.0 | mmcblk0p18 |

### 3. Boot Areas (protected partitions)

| Device | Size | Notes |
|--------|------|-------|
| mmcblk0boot0 | 4 MiB | Boot0 partition (eMMC boot medium) |
| mmcblk0boot1 | 4 MiB | Boot1 partition (eMMC boot medium) |
| mmcblk0rpmb | 4 MiB | Replay-protected memory block |

### 4. Frp Status

- **Frp partition does NOT exist** in the live GPT or by-name directory. 
- Prior documentation listed frp; this has been purged from all live-state docs per the 2026-12-18 evidence.
- Backup history records (`device-backup-manifest.txt`, `bringup-log.md`) still mention frp from the 2026-11-30 backup, but these are **historical** and do not reflect the live device state.

### 5. Partition Verification

| Cross-Check | Result |
|-------------|--------|
| GPT `#6` (lk) start LBA 58880 | Confirmed by `gpt_find_partition("lk")` (recon doc) |
| All 18 by-name symlinks → mmcblk0pN | Confirmed live via `ls -la /dev/block/platform/mtk-msdc.0/by-name/` |
| Live GPT has 18 entries (not 19) | Confirmed via `fdisk -l` |
| No frp in live GPT | Confirmed live via by-name directory |

---

## References

- `docs/hardware/device-recon-20261218.md` — full partition inventory
- `docs/hardware/MEMORY_MAP.md` — memory map evidence
- `docs/evidence/phase0/investigation-01/by-name.md` — raw by-name capture
- `docs/evidence/phase0/investigation-01/SHA256SUMS.md` — integrity hashes
