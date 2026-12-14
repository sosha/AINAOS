# Boot logo partition (LK splash) — replacing the BLU logo

Status: **working on hardware**. LK displays image 0 from the `logo`
partition before jumping to the kernel; a custom AINAOS splash flashes
briefly at power-on (LK does not linger on it), then AINAOS boots.

## Partition format (reverse-engineered from the stock backup)

`logo` is 8 MiB (`mmcblk0p11` on BLU Pure XL — 8192 KiB in
`docs/hardware/stock-runtime/partitions.txt`; `mmcblk0p13` is the 10240 KiB
`expdb`, not the logo). Stock backup:
`backups/stock-20261130/logo.img`, sha256
`dbef688215262b8448376b75e92bff59d62f5a22712cb4f96b5a9d1401d9e03f`
(see `backups/stock-20261130/MANIFEST.sha256`).

| Offset | Contents |
|---|---|
| 0 | Header sector (512 B): u32 @0 (unknown, kept verbatim), u32 @4 = total image-area size (4016335), `"LOGO"` magic @8, zero padding |
| 512 | Table sector (368 B): u32 count = 90, u32 total (same value), then 90 u32 offsets relative to 512, one per image |
| 880 | Image 0 zlib stream (86040 bytes on stock), decompresses to 1440x2560 RGBA8888 (14,745,600 bytes) — the normal-boot splash (stock: white BLU wordmark) |
| +86408 … | Images 1..89, same zlib/RGBA format, concatenated; rest of partition zero |

Pixel order in the partition streams is **BGRA8888** (little-endian
`0xAARRGGBB`, i.e. red and blue swapped relative to the framebuffer). This
is not the same as the dashboard framebuffer, which is RGBA8888
(little-endian `0xAABBGGRR`). `tools/make_logo.py` renders in RGBA, then
`to_logo_bgra()` swaps R/B immediately before zlib compression, so the
on-screen colours come out as designed (orange stays orange, not blue).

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
    --out build/logo-ainaos.img --png build/logo-ainaos.png

adb reboot bootloader          # or Vol-Down+Power from AINAOS
fastboot flash logo build/logo-ainaos.img
fastboot flash boot build/boot.img   # AINAOS kernel, if not already flashed
fastboot reboot
```

Restore stock splash (e.g. with stock Android):
`fastboot flash logo backups/stock-20261130/logo.img`.

### Flashing from TWRP (no fastboot) — use the raw block node

TWRP's `/dev/block/platform/mtk-msdc.0/by-name/` only exposes boot, cache,
recovery, system and userdata; **there is no `logo` symlink**. Writing to
that path silently creates a junk regular file in the tmpfs and the
partition is never touched (observed 2026-12-13: three "successful"
`dd ... of=.../by-name/logo` flashes left the logo partition byte-identical).

Use the raw node and write the **whole file** (the logo is 8 MiB; the old
`bs=51200 count=1` habit writes only 50 KB, so slots 3..50 — the charging
wave frames — never land):

```sh
# logo (mmcblk0p11, 8 MiB) — no count: dd copies to EOF
adb push build/logo-ainaos.img /tmp/logo.img
adb shell "dd if=/tmp/logo.img of=/dev/block/mmcblk0p11 bs=4096; sync"

# boot (mmcblk0p7, 16 MiB)
adb push build/boot.img /tmp/boot.img
adb shell "dd if=/tmp/boot.img of=/dev/block/mmcblk0p7 bs=4096; sync"

# verify
adb shell "dd if=/dev/block/mmcblk0p11 bs=4096 count=2048 | sha256sum"
```

The readback sha256 must equal the host file's sha256 exactly.

The generated `logo-ainaos.img` is a build artifact — never commit it
(`make check-no-blobs`); only the generator tool is in the repo.

## Design (current splash, v4)

Matches the `BRAND/splash.png` mockup (dark-on-white) inverted by role
onto flat ink (`#141414`); there is no tile, rule or footer text:

- a large `ø` (Gucina Regular) centred above the wordmark, in the softer
  MUTED tone — the mockup's `#1E1E1E` half;
- "aina" in Gucina Bold **PAPER** (`#F3F0E8`, the bright half) and "os" in
  Gucina Regular **MUTED** (`#C9C5BC`) on a shared baseline (ink bottom
  y = 1430); the mockup's x-height runs ~1.16x FreeType's at the
  width-matched size, so the wordmark layer is stretched vertically to
  the mockup's proportions;
- the tagline "aina is not an os" in lowercase Gucina Regular MUTED,
  below-right of the wordmark;
- a handwritten red correction: "just" in **Welcome Darling** tucked
  under the "os", with a "^" caret in **Lucida Handwriting Italic**
  pointing into the tagline between "not" and "an" — both `#C12127`,
  the mockup's annotation red. The tagline therefore reads "aina is
  just not an os".

Fonts are referenced, never copied into the repo: Gucina from the
per-user Windows font install
(`%LOCALAPPDATA%\Microsoft\Windows\Fonts\Gucina-{Bold,Regular}.ttf`,
`/mnt/c/...` under WSL) or `$AINAOS_GUCINA_BOLD` /
`$AINAOS_GUCINA_REGULAR`; Welcome Darling (`Welcome Darling.otf`, same
install, `$AINAOS_WELCOME_DARLING`); Lucida Handwriting Italic
(`C:\Windows\Fonts\LHANDW.TTF`, `$AINAOS_LUCIDA_HAND`).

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
| 85 | 856x856 bolt screen LK shows while plugged in at 100% (AINAOS: green bolt + "fully charged / disconnect from charger") |
| 86 | 856x856 "Power is low" bolt screen |
| 87 | Full-size near-black (max channel 40), faint center graphic — left stock |
| 88 / 89 | 856x856 "Charging paused. Battery temperature is too low/high." |

`tools/make_logo_charge.py` builds a fully branded partition: it applies
the slot-0 splice via `make_logo.py`, then replaces slots 1, 2, 3..50,
51..83, 84, 85, 86, 88 and 89 with AINAOS-styled frames, each zero-padded
to its stock slot length and R/B-swapped to BGRA. The 856x856 frames use
a **pure black** background (`0,0,0,255`) instead of ink: LK centres the
square on the black panel, so the frame edges are invisible (v1's
`#141414` square read as a grey box). Orange wave fill and warning
accents are kept. The digit glyphs (51..83) are re-rendered in Gucina
(characters identified from stock: slots 51/62/73 are `%`, then `0`..`9`
per set) on backgrounds matched to our frames the way stock matched its
own teal fill: set 1 pure black, sets 2/3 brand orange — stock glyphs
left in place would patch `#131313`/teal rectangles over our frames.
Glyph alpha is quantized to 3 levels so each stream fits its small
stock slot (204-680 B; full AA needs ~1-1.6 KB and the splice cannot
grow slots). Slot 87 stays stock. Verified host-side: sha256
`63c70dcc…`, all streams fit their slots (wave frames ~7 KB vs
~53-95 KB slots, digits ~90-280 B), round-trip exact, untouched slots
byte-identical. Whether LK actually composites the `%` overlay during
off-mode charging (and over which set) still needs the on-device
observation in #122/#137.

Slot 85 is only 13856 compressed bytes on stock, so a two-line caption
does not fit at the single-line 52 px size (measured 15544 B). Multi-line
captions therefore render at 40 px / 50 px leading (12748 B, fits).
Keep this in mind when changing that screen's text.

Slot 0 uses `BRAND/splash-beta.png` re-roled onto the dark ink palette
(`make_logo.build(..., ink=True)`): the mockups in `BRAND/` are
dark-on-white, but the panel splash should be ink with paper glyphs.
`make_logo.py --png-ink` exposes the same transform for standalone use.

```sh
python3 tools/make_logo_charge.py --stock backups/stock-20261130/logo.img \
    --out build/logo-ainaos-charge.img --preview-dir build/charge-preview
fastboot flash logo build/logo-ainaos-charge.img
```

## In-kernel dashboard wordmark

The HOME screen is now a WP7 start-screen tile grid (6 columns, flat
tiles) with no hero banner, so the baked wordmark is no longer drawn on
the dashboard — the brand lives in the status strip (`ainaos v0.1`) and
the LK splash. The bitmap is still available: `aina` in Gucina Bold
(COL_PAPER) + `os` in Gucina Regular (COL_MUTED), baked host-side to a
380x87 1-bpp bitmap (`gui/bridge/fb_wordmark_hal.S`, generated by
`tools/gen_fb_wordmark.py` from the same Gucina TTFs) and blitted by
`fb_draw_wordmark` (`gui/bridge/fb_font_hal.S`). Regenerate the data file after
design changes; do not hand-edit it.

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
- 2026-12-10: discovered the logo partition is BGRA, not RGBA — every
  emitted stream was R/B-swapped, which is why the first charge screen
  showed a blue bolt and wrong hues (#120). `make_logo.py` and
  `make_logo_charge.py` now swap on emit; charge frames switched to pure
  black backgrounds (#122).
- 2026-12-10: v3 splash (`ø` + swapped wordmark + lowercase right-aligned
  tagline) generated, sha256 `4aae10e4…`; charge image regenerated with
  BGRA + black frames, sha256 `e873ba14…`. Flashed boot (Metro tranche 1
  dashboard, #125) and charge logo; on-device photos pending.
- 2026-12-10: #120 verified on device — orange bolt/colours correct
  after the BGRA emit swap (photo evidence). #122 verified: charge
  digit glyphs re-rendered on matched backgrounds — no grey edge,
  wave frames animate. Charge logo flashed to `logo` (p11),
  sha256 `63c70dcc50a460792a0dc46358190399d5c059f2c4ca7a1ea51a7cea17752fb6`,
  write + readback exact.
- 2026-12-10: v3 splash (#121) flashed and accepted as-is by the
  owner (no further geometry/colour changes).
- 2026-12-11 session end: stock boot restored to `boot` (p7,
  readback sha256 `cf2b71c1…`) and Android verified booting
  (`sys.boot_completed=1`). The AINAOS charge logo was deliberately
  left on `logo` (owner decision — do not restore the stock logo);
  readback verified `63c70dcc…`. Stock copies remain on-device at
  `/sdcard/ainaos-stock/` and host-side in `backups/device-verify/`.
- 2026-12-11: v4 splash generated from the redrawn `BRAND/splash.png`
  (tagline gains the red handwritten "just ^" correction; ø and tagline
  take the muted tone). Render boxes verified against the mockup
  (within ~2 px); charge image rebuilt (sha256 `6ad551e8…`, build
  artifact, not flashed — on-device `logo` still carries the accepted
  v3 charge image `63c70dcc…` pending a flash session).
- 2026-12-13: **false-positive flashes found.** The `by-name/logo`
  writes above were going to a tmpfs file, not p11 (no symlink in
  TWRP); separately `bs=51200 count=1` truncated logo writes to 50 KB.
  Reflashed via `/dev/block/mmcblk0p11 bs=4096` (full 8 MiB), readback
  sha256 `98c50144d944c263e8f45fd395c893c0873861d19578d2057af10d46a2fde050`
  exact; all 90 slots decompress to their expected RGBA sizes. `boot`
  (p7) reflashed to `6012fc60…` readback-exact. Slot 0 in this image is
  the `BRAND/splash-beta.png` render **as supplied** — white background,
  black wordmark, shortened tagline — rather than the inverted-ink v4
  design; confirm with the owner which one is wanted. Stock restore
  copies on-device now also include `stock-recovery.img` plus
  `README.txt` (hashes match `backups/stock-20261130/MANIFEST.sha256`).

## Device verification - charge UI and splash (#120, #122, #137)

Device: BLU Pure XL (`logo` = `mmcblk0p11`, 8192 KiB). This section records
what was observed on the phone; it does not replace the host-side stream
checks above.

- **Flashed image:** the branded charge partition (`tools/make_logo_charge.py`)
  is on the device, sha256 `63c70dcc...` (the `e873ba14...` build above was
  regenerated after the BGRA/black-frame fixes). `boot` (`mmcblk0p7`) carried
  the PMU-udelay build (`72241782...`) during the bisect; stock boot was
  restored afterwards (see the session-end bullet above).
- **Off-mode charge screen:** verified on device. The bolt screen renders
  **orange**, on a **pure-black** 856x856 frame with no visible grey square.
  The charging wave frames fill in orange and the percentage digits composite
  over the wave. This confirms the R/B swap fix from #120 (the earlier
  blue-bolt capture) and the pure-black backgrounds from #122.
- **Boot splash:** the v3 splash (`o` + wordmark + tagline) is accepted
  **as-is** for #121. As with v1/v2 it flashes briefly at power-on; LK does
  not linger, so there is no stable frame to photograph.
- **Decision:** the branded logo **stays** - it is not a temporary test
  image. Do **not** restore the stock BLU splash.
- **Stock copies:** the device keeps its own untouched copies at
  `/sdcard/ainaos-stock/stock-logo.img` and
  `/sdcard/ainaos-stock/stock-boot.img`. The host-side reference remains
  `backups/stock-20261130/{logo,boot}.img` with the hashes in
  `backups/stock-20261130/MANIFEST.sha256`. These are recovery copies only;
  flashing them back is an explicit owner decision, not a routine step.
- No logo/partition writes were performed while recording this evidence.

### 2026-12-14 — AINAOS charge logo flashed and verified

- **Flashed image:** `logo-ainaos-charge.img` (generated via `tools/make_logo_charge.py`)
- **SHA256:** `a7a56123ba122136c5df8b0bcce1d5140c68b21a8b7f82252727ccab796acd2d`
- **Flash method:** `dd if=/sdcard/ainaos-stock/logo-ainaos-charge.img of=/dev/block/mmcblk0p11 bs=4096`
- **Verification:** Readback SHA256 matches exactly
- **Note:** Green bolt + lowercase "fully charged - disconnect from charger" design on slot 85
