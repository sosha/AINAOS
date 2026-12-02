# eMMC size and full-dump plan (issue #3)

The old note in `general.md` treated a readback length of `0xE9000000`
(3,774,873,600 B, ~3.9 GB) as "all 64 GB". That is wrong. This note records the
real geometry read from the live device and the plan for a complete dump if one
is ever needed.

## Measured geometry (2026-12-03)

| Fact | Value | Source |
|---|---|---|
| eMMC sectors | `122,142,720` (512-byte sectors) | `/sys/block/mmcblk0/size` |
| eMMC bytes | `62,537,072,640` B (`0xE8F800000`) | sectors x 512 |
| Capacity class | 64 GB class, ~58.2 GiB usable | computed |
| Kernel view | `61,071,360` 1 KiB blocks = same bytes | `/proc/partitions` |
| Last GPT entry (`sgpt`) | start `0xE8F780000`, size `0x80000` | `pgpt.img` / scatter |
| End of `sgpt` | `0xE8F800000` = `62,537,072,640` | computed |

`sgpt` ends **exactly** at the measured device size. That is the strongest
consistency check available: the partition table was written for this exact
eMMC, and there is no hidden tail beyond the backup GPT.

The raw logs are in `docs/hardware/stock-runtime/partitions.txt`,
`mmc-size.txt` and `iomem.txt`.

## Why the old number was wrong

`0xE9000000` is 3.9 GB, not 64 GB. It looks like a truncated/32-bit readback
length. The real device is a 64 GB unit; a 32 GB variant would be about
`61,071,360` sectors (`~29.1 GiB`), which is roughly half of the measured
`122,142,720`. `README.md` already records the corrected value; this note is
the evidence behind it.

## What is already backed up

The safety backup in `backups/stock-20261130/` covers everything needed to
restore the boot chain and radio identity, not the whole user area:

- the 16 boot-chain GPT partitions (`boot`, `recovery`, `lk`, `seccfg`,
  `proinfo`, `protect1`, `protect2`, `secro`, `tee1`, `tee2`, `logo`, `para`,
  `frp`, `expdb`, `nvram`, `flashinfo`),
- `pgpt.img` and `sgpt.img`,
- `boot0.img` and `boot1.img` (4 MiB each; the preloader lives in `boot0`),
- `/data/nvram` as `data-nvram.tar.gz`.

`system`, `cache` and `userdata` are deliberately excluded; they are
reinstallable or disposable. See `docs/hardware/device-backup-manifest.txt`.

## Full-dump plan (only if needed)

A full user-area dump is **not** required for bring-up. If a complete image is
needed later (e.g. filesystem research), use one of these:

### Option A - chunked read over ADB (recommended)

Stream each chunk to the host and never store the whole image on `/sdcard`.
The user area is exactly `59,640` MiB, so 1 GiB chunks give 58 full chunks and
a final 248 MiB chunk:

```bash
mkdir -p dump
for i in $(seq 0 57); do
  adb exec-out su -c "dd if=/dev/block/mmcblk0 bs=1048576 skip=$((i*1024)) count=1024" \
      > "dump/mmcblk0.$i.img"
done
adb exec-out su -c "dd if=/dev/block/mmcblk0 bs=1048576 skip=59392 count=248" \
    > "dump/mmcblk0.58.img"
```

Then dump the two boot partitions (4 MiB each):

```bash
adb exec-out su -c "dd if=/dev/block/mmcblk0boot0 bs=4096 count=1024" > dump/boot0.img
adb exec-out su -c "dd if=/dev/block/mmcblk0boot1 bs=4096 count=1024" > dump/boot1.img
```

Chunk boundaries:

| Files | Range | Size |
|---|---|---|
| `mmcblk0.0.img` .. `mmcblk0.57.img` | 0 .. 62,277,025,791 | 58 x 1 GiB |
| `mmcblk0.58.img` | 62,277,025,792 .. 62,537,072,639 | 248 MiB |
| `boot0.img`, `boot1.img` | eMMC boot areas | 4 MiB each |

Total data: `62,545,461,248` B (`58.25 GiB`) including boot0/boot1.
Required host free space: **at least 64 GiB** (allow checksums and filesystem
overhead). This is 59 files, so a FAT32 host filesystem is fine.

### Option B - mtkclient

With the phone in BROM mode, `mtkclient` can read the whole flash to one image:

```bash
python mtk.py rf full.emmc.img
```

This needs ~64 GiB free and a working BROM connection. It is slower than ADB
and should only be used when Android/root is unavailable.

## Rules

- Never dump to, or store, the image inside the git repo. `backups/` is
  git-ignored; keep it that way.
- Hash every chunk (`sha256sum`) and record the chunk list, so a later restore
  can prove it reassembled the same bytes.
- Do not write any of these images back except in disaster recovery; see
  `docs/restore.md`.
