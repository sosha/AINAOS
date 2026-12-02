# Scatter layout verification (issue #6)

The MTK scatter file is a write map: a wrong `physical_start_addr` or
`partition_size` can overwrite another partition. This note records how
`device/blu-pure-xl/scatter.txt` was checked against the actual device, and
why the Gionee E8 factory scatter is not a drop-in replacement.

## Sources

| Artifact | Path | Role |
|---|---|---|
| Device GPT backup | `backups/stock-20261130/pgpt.img` | Authoritative partition table read from the phone |
| AINAOS scatter | `device/blu-pure-xl/scatter.txt` | The map used for this device |
| Gionee E8 factory scatter | `reference/firmware/MT6795_Android_scatter.txt` | Reference only; targets a different capacity |

These blobs are gitignored, so the check is a local pre-flash step, not a CI
gate.

## Result

`device/blu-pure-xl/scatter.txt` matches the device GPT for all 19 GPT
partitions (name, physical start and size, byte for byte). It additionally
lists three entries that are not GPT partitions by design:

- `preloader` - lives in eMMC boot1, not in the user-area GPT.
- `pgpt` - the primary GPT itself.
- `sgpt` - the backup GPT at the end of the user area.

All three are marked `is_download: false` with `file_name: NONE`, so SP Flash
Tool cannot write them by accident.

## Factory scatter differences (resolved)

The Gionee E8 factory scatter differs from this device in exactly these places:

| Partition | Device GPT / AINAOS scatter | Gionee factory scatter | Resolution |
|---|---|---|---|
| `userdata` | `0xD4800000`, size `0xDB9F80000` (~54.9 GiB; 64 GB class) | `0xD4800000`, size `0x60000000` (1.5 GiB; 16 GB class) | Different hardware capacity. Keep the device value. |
| `flashinfo` | `0xE8E780000`, size `0x1000000` | `0xFFFF0084` | MTK sentinel address; do not use as a physical address. Keep the device value. |
| `sgpt` | `0xE8F780000`, size `0x80000` | `0xFFFF0004` | MTK sentinel address; keep the device value. |
| `secro` | `type: NORMAL_ROM` | `type: EXT4_IMG` | Cosmetic type label; start/size match. |
| `preloader`, `lk`, `tee1`, `tee2` | `is_download: false` | `is_download: true` | Intentional AINAOS safety policy: never flash the preloader or boot chain from a scatter. |

The `userdata` size is the important one. `0xDB9F80000` ends at
`0xE8E780000`, exactly where the GPT places `flashinfo`, and `flashinfo` ends
at `0xE8F780000`, exactly where `sgpt` starts. The factory's `0x60000000`
does not line up with either, confirming it is the 16 GB variant.

## Reproduce

```bash
python3 tools/check_scatter.py \
    --gpt backups/stock-20261130/pgpt.img \
    --scatter device/blu-pure-xl/scatter.txt \
    --factory reference/firmware/MT6795_Android_scatter.txt
```

Expected tail:

```
RESULT: PASS (device scatter matches the GPT)
```

The script fails on any missing partition, byte-different start/size, or
unexpected extra entry. `flashinfo` and `sgpt` in the factory file are reported
as `SENTINEL` and excluded from the physical comparison.

## Safety reminder

- Flash only `boot` (and later `cache`) during AINAOS development.
- Never enable `preloader`, `lk`, `tee1` or `tee2` in SP Flash Tool.
- `nvram` (`0x380000`) holds IMEI/radio calibration; it is backed up but not
  part of this write map.
