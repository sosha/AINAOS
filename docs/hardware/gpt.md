# GPT parser (`kernel/gpt.S`)

Reads and validates the primary GPT from eMMC (MSDC0, `hal/mmc_hal.S`)
and caches the partition entry array for `gpt_find_partition` /
`gpt_list_partitions`. Sector size is 512 bytes throughout.

## On-disk layout as parsed

| LBA | Contents | Validation |
|---|---|---|
| 0 | Protective MBR | signature `0xAA55` at `0x1FE`; protective type `0xEE` at `0x1C2` (446+4) |
| 1 | GPT header (`EFI PART`) | signature; revision ≥ 1.0; size ≥ 92; CRC32 over `header_size` bytes (capped at 512) with the CRC field zeroed; `current_lba == 1` |
| `entry_lba` | Partition entry array | `ceil(count*128/512)` blocks read; CRC32 over `count*128` bytes |

Header fields used: `part_entry_lba` (0x48), `part_entry_count` (0x50),
`part_entry_size` (0x54, must be 128), `part_array_crc32` (0x58).
`first/last_usable_lba` and the count are cached in `g_gpt_*` globals;
the array itself is cached in the 16 KiB BSS buffer `g_gpt_array_buf`
(max 128 entries — zeroed on every `gpt_init` so a re-init with a
smaller count leaves no stale entries; `find`/`list` iterate the
cached count).

## The MT6795 variant: 18 entries, not 128

The UEFI default is 128 entries. The live BLU Pure XL GPT declares
**`part_entry_count = 18`** (verified via `fdisk -l /dev/block/mmcblk0` and
GPT parser `gpt_list_partitions`). The backup `pgpt.img` (taken
2026-11-30 from the `backups/` directory) captured count 19; the current
live device has 18 entries. The parser therefore accepts any count in
1..128 and scales the array read length and CRC with it. A parser that
hard-requires 128 (or CRCs 128×128 bytes) rejects this device's table
outright.

The scatter cross-check for this table is host-side:
`tools/check_scatter.py --gpt backups/stock-20261130/pgpt.img --scatter
device/blu-pure-xl/scatter.txt` → PASS (see
`docs/hardware/scatter-comparison.md`).

## API

| Function | Returns |
|---|---|
| `gpt_init()` | 0, or negative: -1 MBR read, -2 MBR sig, -3 MBR type, -4 header read, -5 header sig, -6 revision, -7 size, -8 header CRC, -9 header LBA, -10 count, -11 entry size, -12 array read, -13 array CRC. Each failure also prints a `GPT: ...` line on UART. |
| `gpt_find_partition(name, len)` | first LBA of the named partition (ASCII name matched against UTF-16LE), or -2 ENOENT / -22 EINVAL (not initialised) / -5 EIO. Sign-extended in x0. |
| `gpt_partition_range(name, len)` | x0 = first LBA, x1 = inclusive last LBA (added for #108 so `expdb_init` can size-check the `expdb` partition before using its ring); x0 < 0 as above on error |
| `gpt_list_partitions()` | prints `[idx] name start=.. end=.. size=..` per valid entry |
| `gpt_crc32(crc, data, len)` | ISO-HDLC CRC-32 (poly `0xEDB88320`), zlib-compatible |

## Shell commands

```
gpt                    init MMC+GPT, list partitions
part list              same as gpt
part find <name>       print `part: <name> lba=<first_lba>` or `part: err=0x...`
```

On QEMU (no eMMC) an optional trailing hex argument selects a RAM
image base served by `hal/mmc_stub_qemu.S`, e.g. `gpt 0x46000000`.
On MT6795 the argument is ignored and the real MSDC0 driver is used.

## Testing without hardware (`tests/unit/test_gpt.sh`)

Four GPT images are generated in Python and loaded into QEMU RAM with
`-device loader,...`:

| Base | Image | Expected |
|---|---|---|
| `0x46000000` | count=18, exact device table (read from live GPT) | lists all 18; `part find boot` → `lba=59648` |
| `0x46100000` | count=128, UEFI layout | lists its 3 entries |
| `0x46200000` | one flipped array byte | `GPT: partition array CRC mismatch` |
| `0x46300000` | one flipped header byte | `GPT: header CRC mismatch` |

Run: `bash tests/unit/test_gpt.sh` (part of `make test`).

## Bugs found by the QEMU test (2026-12-09) — all latent from the first version

The parser had never successfully parsed a real GPT. In discovery order:

1. **Header signature constants swapped.** Offset 0 holds `"EFI "`
   (`0x20494645`) and offset 4 `"PART"` (`0x54524150`); the code compared
   them the other way round.
2. **`gpt_crc32` clobbered caller registers.** It used `w22` as the
   polynomial and `x21` as the length without saving them, destroying
   the caller's stored CRC (`w22` → compare against `0xEDB88320` always
   failed) and the partition-array buffer pointer (`x21`).
3. **Protective-MBR type offset wrong.** Code read offset `0x04`
   (always 0 on this device); the type byte is at `0x1C2`.
4. **`part_entry_count == 128` hard-required** (device: 18) and the
   array CRC covered a hardcoded 128×128 bytes.
5. **Error returns zero-extended.** `mov w0, #ENOENT` reads as a large
   positive in x0; now `mov x0, #ENOENT` (sign-extended).
6. **Name printing passed the char in w0.** `uart_putc` takes it in w1
   (`hal/uart_hal.S`); names printed as one space per character.

## On-device verification (pending a flash)

1. `make PLATFORM=mt6795 bootimg`, flash `boot` only (see issue #110).
2. On the shell: `gpt` and `part find boot`.
3. Expect the 18 partitions with the LBAs in `docs/archive/PLAN-2026-11-28.md` §2.4
   (boot at 59648, cache at 6094848); cross-check with
   `tools/check_scatter.py` output. Restore stock `boot.img` afterwards.
