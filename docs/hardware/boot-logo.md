# Boot logo partition (LK splash) — replacing the BLU logo

Status: **working on hardware**. LK displays image 0 from the `logo`
partition before jumping to the kernel; a custom AINAOS splash flashes
briefly at power-on (LK does not linger on it), then AINAOS boots.

## Partition format (reverse-engineered from the stock backup)

`logo` is 8 MiB (`mmcblk0p13` on BLU Pure XL). Stock backup:
`backups/stock-20261130/logo.img`, sha256
`dbef688215262b8448376b75e92bff59d62f5a22712cb4f96b5a9d1401d9e03f`
(see `backups/stock-20261130/MANIFEST.sha256`).

| Offset | Contents |
|---|---|
| 0 | Header sector (512 B): u32 @0 (unknown, kept verbatim), u32 @4 = total image-area size (4016335), `"LOGO"` magic @8, zero padding |
| 512 | Table sector (368 B): u32 count = 90, u32 total (same value), then 90 u32 offsets relative to 512, one per image |
| 880 | Image 0 zlib stream (86040 bytes on stock), decompresses to 1440x2560 RGBA8888 (14,745,600 bytes) — the normal-boot splash (stock: white BLU wordmark) |
| +86408 … | Images 1..89, same zlib/RGBA format, concatenated; rest of partition zero |

Pixel order is R,G,B,A in memory, matching the framebuffer tokens used
by `drivers/fb_ui.S` (RGBA8888 little-endian `0xAABBGGRR`).

## Replacement technique (slot-preserving splice)

`tools/make_logo.py` replaces **only image 0's stream**: the new design
is zlib-compressed (level 9) and zero-padded to the original 86,040-byte
slot, so the header words, the offset table, and images 1..89 remain
byte-identical and no size field changes. The tool asserts all of this
(including a decompress round-trip) before writing the image.

## Build / flash / restore

```sh
# WSL (Python host tooling only; needs Pillow + Gucina TTFs, see below)
python3 tools/make_logo.py --stock backups/stock-20261130/logo.img \
    --out build/logo-ainaos.img --save-render build/logo-ainaos.png

adb reboot bootloader          # or Vol-Down+Power from AINAOS
fastboot flash logo build/logo-ainaos.img
fastboot flash boot build/boot.img   # AINAOS kernel, if not already flashed
fastboot reboot
```

Restore stock splash (e.g. with stock Android):
`fastboot flash logo backups/stock-20261130/logo.img`.

The generated `logo-ainaos.img` is a build artifact — never commit it
(`make check-no-blobs`); only the generator tool is in the repo.

## Design (current splash)

Dark ink background (`#141414`, slab-metro COL_INK), orange tile + rule
accents, and the wordmark from the `BRAND/splash.png` mockup set in
**Gucina**: "aina" in Gucina Bold and "os" in Gucina Regular on a shared
baseline. On the dark background the mockup's dark-on-white shading is
inverted: "aina" carries the darker muted tone (`#C9C5BC`) and "os" the
slightly lighter paper tone (`#F3F0E8`). Tagline: "Aina Is Not An Os"
(the AINAOS backronym). Footer: "MT6795 - AARCH64 - EL1".

Gucina is referenced from the per-user Windows font install
(`%LOCALAPPDATA%\Microsoft\Windows\Fonts\Gucina-{Bold,Regular}.ttf`,
`/mnt/c/...` under WSL) or `$AINAOS_GUCINA_BOLD` /
`$AINAOS_GUCINA_REGULAR`; it is never copied into the repo.

## Charge / off-mode slots (reverse-engineered)

LK also draws the off-mode charging UI from this partition. Slot map
(determined by decompressing the stock backup; 856x856 slots are centered
on the 1440x2560 panel by LK):

| Slot(s) | Contents (stock) |
|---|---|
| 0 | Normal-boot splash, 1440x2560 (white BLU wordmark) |
| 1 | Second full-size logo, 1440x2560 ("BLU / BOLD LIKE US / android") |
| 2 | 856x856 battery-full frame (filled circle, baked "100%") |
| 3..50 | 856x856 charging animation: 4 fill bands x 12 wave frames (band area measured ~8% / 21% / 65% / 93%) |
| 51..83 | 30x46 digit glyphs `0`-`9` + `%` (47x46), three color sets — LK overlays the percentage on the wave frames |
| 84 | 856x856 over-voltage warning ("Over Voltage please disconnect the charger") |
| 85 | 856x856 "Charging" bolt screen |
| 86 | 856x856 "Power is low" bolt screen |
| 87 | Full-size near-black (max channel 40), faint center graphic — left stock |
| 88 / 89 | 856x856 "Charging paused. Battery temperature is too low/high." |

`tools/make_logo_charge.py` builds a fully branded partition: it applies
the slot-0 splice via `make_logo.py`, then replaces slots 1, 2, 3..50,
84, 85, 86, 88 and 89 with AINAOS-styled frames (ink background, orange
wave fill / warning circles, brand tile, Gucina captions), each
zero-padded to its stock slot length. Digit glyphs (51..83) and slot 87
stay stock until on-device charging tests show how LK composites the
percentage overlay. Verified host-side: sha256 `7b9724f2...`, all streams
fit their slots (wave frames ~7 KB vs ~53-95 KB slots), round-trip exact,
untouched slots byte-identical.

```sh
python3 tools/make_logo_charge.py --stock backups/stock-20261130/logo.img \
    --out build/logo-ainaos-charge.img --preview-dir build/charge-preview
fastboot flash logo build/logo-ainaos-charge.img
```

## In-kernel dashboard wordmark

The HOME hero wordmark matches the splash: `aina` in Gucina Bold (COL_MUTED)
+ `os` in Gucina Regular (COL_PAPER). The kernel is assembly-only, so the
wordmark is baked host-side to a 380x87 1-bpp bitmap
(`drivers/fb_wordmark_data.S`, generated by `tools/gen_fb_wordmark.py`
from the same Gucina TTFs) and blitted by `fb_draw_wordmark`
(`drivers/fb_font.S`) from the HOME hero position (48,96); the caption
moved from y=176 to y=200. Regenerate the data file after design changes;
do not hand-edit it.

## Hardware verification

- 2026-12-09: v1 splash (DejaVu) flashed (`logo` 8192 KB OKAY + `boot`
  38 KB OKAY, image sha256 `c3e0cc10…`). User-observed: the splash
  flashes briefly at power-on and the phone boots straight into AINAOS —
  too fast to photograph, no BLU linger.
- 2026-12-10: v2 splash (Gucina design above) flashed logo-only
  (8192 KB OKAY, sha256 `e2430a71…`), rebooted into AINAOS.
- 2026-12-10: dashboard Gucina wordmark kernel flashed boot-only
  (40 KB OKAY, image sha256 `728dc622…`, payload `4f761745…`;
  `make test` + `make PLATFORM=mt6795 test` 31 PASS each). Charge-mode
  logo image (`7b9724f2…`) flashed logo-only (8192 KB OKAY); on-device
  boot-splash sequence and off-mode charging photos pending.
