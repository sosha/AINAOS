# Safety: How to Never Hard-Brick the Pure XL (or any MT6795)

> **Read this before flashing anything.**

## Golden Rule

**Never flash, write, erase, or "repair" the preloader.**

In SP Flash Tool the partition list looks like:

```
preloader  lk  boot  system  [x]
```

Uncheck **preloader**. Always. Leave it unchecked forever.

The correct scatter (`device/blu-pure-xl/scatter.txt`) already marks it
`is_download: false` and `file_name: NONE`. You do not need to touch it
for AINAOS. If you leave the preloader alone, you can flash garbage to
every other partition and still recover.

### Why

- The preloader lives in eMMC boot0 at offset 0 and is the first stage
  after the BROM.
- It initialises DRAM and loads LK. If it is corrupted, the phone can
  only be recovered through BROM/Download Agent (mtkclient or SP Flash
  Tool), and only if the BROM is not locked.
- Treat it as **write-once**.

## Unbrick Insurance — Backups

Do these **before** any flash, in order:

1. **NVRAM / IMEI (do this first, always)**
   ```bash
   adb shell dd if=/dev/block/mmcblk0p2 of=/sdcard/nvram.img
   adb pull /sdcard/nvram.img
   ```
   Hash it and keep two copies off-device. This holds the IMEI and radio
   calibration. Lose it and the phone becomes a tablet, permanently.

2. **Critical partitions** (via TWRP `dd`, or mtkclient):
   `boot`, `recovery`, `lk`, `seccfg`, `proinfo`, `protect1`, `protect2`,
   `secro`, `tee1`, `tee2`, `logo`, `para`, `expdb`.
   Store them with SHA-256 sums and a note of the stock build.
   See `docs/evidence/device-backup-manifest.txt` for the completed set.

3. **Full user-area dump** (mtkclient):
   ```bash
   python mtk.py rf flash.bin
   ```
   Dump in chunks. Do **not** trust the old instruction of
   "start 0x0 length 0xE9000000 (all 64 GB)": `0xE9000000` is about
   3.9 GB, not 64 GB. The partition table on the 64 GB unit ends near
   `0xE8F780000`. Compute the real size first:
   ```bash
   adb shell cat /sys/block/mmcblk0/size            # 512-byte sectors
   adb shell blockdev --getsize64 /dev/block/mmcblk0
   ```

4. **Verify the backup**: restore the stock `boot.img`, boot Android,
   and confirm the IMEI is present (`*#06#` or
   Settings → About → Status).

## Recovery

- **Preferred:** TWRP on the recovery partition.
  Power off → Vol Up + Power.
  If TWRP boots, you can fix anything except the preloader.
- **TWRP image warning:**
  - The old note "TWRP 2.8.6.0 is known-good" is **wrong** for this phone.
    `twrp-2.8.6.0-d802` is for the **LG G2 (d802)**. Do not flash it.
  - Plausible candidate: `twrp-3.1.0-0-x2xtreme.img` (Allview X2
    Xtreme, same MT6795 platform) — **test it, do not assume it.**
- **If no TWRP:** mtkclient (`python mtk.py w boot boot.img`) or
  SP Flash Tool with the correct scatter and only the target partition
  checked.

## Flashing Rules for AINAOS

- Flash only `boot` (and later `cache`) during normal development.
- Use fastboot if LK exposes it (`adb reboot bootloader`); otherwise
  mtkclient; otherwise SP Flash Tool.
- Never use the old `blu-xl/stock/MT6795_Android_scatter*.txt`; it has
  wrong boot/system offsets and omits `lk` and `nvram`.
- After every risky change, restore the stock `boot.img` and confirm
  Android boots before continuing.

## Never Commit

- Serial numbers, IMEIs, NVRAM blobs, or other device-unique secrets
  (see ADR-D8).
- Binary blobs (`.img`, `.dtb`, `.zip`, `.apk`) — they are local-only.
  See `docs/evidence/README.md` for the never-commit rules.