# Scatter layout verification (issue #6)

The MTK scatter file is a write map: a wrong `physical_start_addr` or
`partition_size` can overwrite another partition. This note records how
`device/blu-pure-xl/scatter.txt` was checked against the actual device, and
why the Gionee E8 factory scatter is not a drop-in replacement.

## Sources

| Artifact | Path | Role |
|---|---|---|
| Device GPT backup | `backups/stock-20261130/pgpt.img` | Authoritative partition table read from the phone |
| AINAOS scatter | `device/blu-pure-xl/scatter.txt` | The GPT-verified write map for this device |
| SPFT scatter | `device/blu-pure-xl/scatter_spft.txt` | The copy SP Flash Tool actually loads; use this one for flashing |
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

## SP Flash Tool loading (proven in recovery, 2026-12-16)

SP Flash Tool v5.1924 rejects `scatter.txt` with
`STATUS_SCATTER_FILE_INVALID (0xC0030001)`: its parser holds addresses/sizes
in 32-bit fields, and this device's real end-of-disk values overflow them
(`flashinfo` at `0xE8E780000`, `sgpt` size/address, the `0xDB9F80000`
`userdata` size). `scatter_spft.txt` is the loader-compatible copy: genuine
MT6795 factory-scatter template (Xiaomi Note 2) with only partition
addresses/sizes substituted from the device GPT. The three sentinel entries
keep factory values (`flashinfo` `0xFFFF0084`, `sgpt` `0xFFFF0004`, factory
`userdata` size `0x60000000`) — none of them is ever downloaded, and the
`boot` entry is identical to the verified map (`0x1D20000`, size
`0x1000000`). `frp` is omitted (not in the factory template; never flashed).
This copy recovered a bootlooping device by flashing only `boot`; procedure:
Download Only, tick BOOT only, set its Location to the stock `boot.img`,
click Download, then connect the powered-off phone on USB (no buttons).

**Host constraint (learned in recovery):** SP Flash Tool + the MediaTek
VCOM drivers only worked from a Windows 7 host. On this project's
Windows 11 machine (build 26300) the preloader port enumerates but fails
to start (Code 10 / "unrecognized USB device") and SPFT cannot flash.
Treat Win7 as the required recovery host; do not plan a recovery that
depends on flashing from Win10/11. Before any future device flash:
verify the wrapped `boot.img` hash on-device, back up `boot` (p7)
first, and never write a raw flat binary to a boot partition.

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

The script validates `scatter.txt` (the SPFT copy intentionally differs in
the three sentinel entries described above). The script fails on any missing partition, byte-different start/size, or
unexpected extra entry. `flashinfo` and `sgpt` in the factory file are reported
as `SENTINEL` and excluded from the physical comparison.

## Safety reminder

- Flash only `boot` (and later `cache`) during AINAOS development.
- In SP Flash Tool, load `scatter_spft.txt` (not `scatter.txt`) and tick ONLY
  `boot`; set its Location explicitly to the intended image.
- Never enable `preloader`, `lk`, `tee1` or `tee2` in SP Flash Tool.
- `nvram` (`0x380000`) holds IMEI/radio calibration; it is backed up but not
  part of this write map.
