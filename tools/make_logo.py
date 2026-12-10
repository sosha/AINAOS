#!/usr/bin/env python3
"""Build a custom MT6795 boot-logo partition image for AINAOS (host tool).

The "logo" partition (8 MiB, mmcblk0p13 on BLU Pure XL) is displayed by LK
before the kernel starts.  Its layout, reverse-engineered from the stock
backup (`backups/stock-20261130/logo.img`, sha256 dbef6882...):

  offset 0    header sector (512 B): u32@0 unknown/kept verbatim,
              u32@4 total size of the image area after the table sector,
              "LOGO" magic at offset 8, zero padding.
  offset 512  table sector (368 B): u32 count (90), u32 total (same value
              as header word1), then `count` u32 offsets relative to 512
              for each zlib-compressed 1440x2560 RGBA8888 image.
              Image 0 starts at 512+368 = 880 and occupies
              offsets[1]-offsets[0] compressed bytes (86040 on stock).

This tool replaces ONLY image 0's compressed stream: the new zlib stream
is zero-padded to the original slot size, so every header word, the offset
table, and images 1..89 stay byte-identical and no size field changes.
Flash with:  fastboot flash logo build/logo-ainaos.img
Restore with the stock backup:  fastboot flash logo backups/stock-20261130/logo.img

Usage (Python host tooling only, runs under WSL `python3`):
  python3 tools/make_logo.py --stock backups/stock-20261130/logo.img \
      --out build/logo-ainaos.img [--png build/logo-ainaos.png]

Without --png, the built-in AINAOS splash is rendered in the Gucina
typeface following BRAND/splash.png (v3): an "ø" mark above the wordmark
("aina" in Gucina Bold, "os" in Gucina Regular on a shared baseline) and
the lowercase tagline "aina is not an os" right-aligned to the wordmark.
On the dark ink background the mockup's dark-on-white shading inverts:
"aina" is the brightest (paper) tone and "os" the muted one.

Pixel format: LK's logo blitter treats logo-partition pixels as BGRA8888
(u32 0xAARRGGBB little-endian), while this tool renders intended RGB.
Every stream is therefore R/B-swapped on emit (issue #120); previews and
round-trip checks keep the intended colours.
Requires Pillow (PIL) and the Gucina TTFs.  Search order per weight:
$AINAOS_GUCINA_BOLD / $AINAOS_GUCINA_REGULAR, then the per-user Windows
font install (%LOCALAPPDATA%\\Microsoft\\Windows\\Fonts, via /mnt/c in
WSL), then /usr/share/fonts.  The font is referenced, never copied into
the repo (binary asset).
"""

import argparse
import hashlib
import os
import struct
import zlib

W, H = 1440, 2560
# Slab-metro design tokens (docs/gui-spec.md / drivers/fb_ui.S).
INK = (20, 20, 20, 255)        # COL_INK    #141414
PAPER = (243, 240, 232, 255)   # COL_PAPER  #F3F0E8
MUTED = (201, 197, 188, 255)   # COL_MUTED  #C9C5BC
ORANGE = (255, 106, 43, 255)   # COL_ORANGE #FF6A2B
FOOT = (140, 136, 128, 255)

_WIN_FONTS = "/mnt/c/Users/user/AppData/Local/Microsoft/Windows/Fonts"
FONT_CANDIDATES_BOLD = [
    os.environ.get("AINAOS_GUCINA_BOLD", ""),
    _WIN_FONTS + "/Gucina-Bold.ttf",
    "/usr/share/fonts/truetype/gucina/Gucina-Bold.ttf",
]
FONT_CANDIDATES_REG = [
    os.environ.get("AINAOS_GUCINA_REGULAR", ""),
    _WIN_FONTS + "/Gucina-Regular.ttf",
    "/usr/share/fonts/truetype/gucina/Gucina-Regular.ttf",
]


def find_font(candidates):
    for path in candidates:
        try:
            with open(path, "rb"):
                return path
        except OSError:
            continue
    raise SystemExit("make_logo: no usable TTF found in %s" % (candidates,))


def render_default():
    from PIL import Image, ImageDraw, ImageFont

    img = Image.new("RGBA", (W, H), INK)
    d = ImageDraw.Draw(img)
    cx = W // 2

    def centered(y, text, font, fill, spacing=0):
        if spacing == 0:
            box = d.textbbox((0, 0), text, font=font)
            d.text(((W - (box[2] - box[0])) // 2 - box[0], y),
                   text, font=font, fill=fill)
            return box[3] - box[1]
        widths = []
        for ch in text:
            b = d.textbbox((0, 0), ch, font=font)
            widths.append(b[2] - b[0])
        total = sum(widths) + spacing * (len(text) - 1)
        x = (W - total) // 2
        for ch, w in zip(text, widths):
            b = d.textbbox((0, 0), ch, font=font)
            d.text((x - b[0], y), ch, font=font, fill=fill)
            x += w + spacing
        return font.size

    f_bold = ImageFont.truetype(find_font(FONT_CANDIDATES_BOLD), 360)
    f_reg = ImageFont.truetype(find_font(FONT_CANDIDATES_REG), 360)
    f_mark = ImageFont.truetype(find_font(FONT_CANDIDATES_REG), 300)
    f_cap = ImageFont.truetype(find_font(FONT_CANDIDATES_REG), 54)

    # "ø" mark above the wordmark (BRAND/splash.png v3), no tile, no rule.
    d.text((cx, 1030), "\u00f8", font=f_mark, fill=PAPER, anchor="ms")
    # Wordmark: "aina" Gucina Bold, "os" Gucina Regular, shared baseline.
    # Mockup is dark-on-white; on ink it inverts to PAPER (aina) and
    # MUTED (os) - "aina" stays the heavier, brighter half.
    baseline = 1360
    adv_aina = f_bold.getlength("aina")
    adv_os = f_reg.getlength("os")
    x0 = (W - (adv_aina + adv_os)) // 2
    d.text((x0, baseline), "aina", font=f_bold, fill=PAPER, anchor="ls")
    d.text((x0 + adv_aina, baseline), "os", font=f_reg, fill=MUTED,
           anchor="ls")
    # Lowercase tagline, right-aligned to the wordmark's right edge.
    d.text((x0 + adv_aina + adv_os, baseline + 80), "aina is not an os",
           font=f_cap, fill=MUTED, anchor="rs")
    return img


def to_logo_bgra(raw):
    """Swap R/B of RGBA8888 pixels for LK's BGRA logo blitter (#120)."""
    out = bytearray(raw)
    out[0::4] = raw[2::4]
    out[2::4] = raw[0::4]
    return bytes(out)


def load_png_rgba(path):
    from PIL import Image

    img = Image.open(path)
    if img.size != (W, H):
        raise SystemExit("make_logo: PNG must be %dx%d, got %s"
                         % (W, H, img.size))
    return img.convert("RGBA")


def build(stock_path, out_path, png_path):
    stock = open(stock_path, "rb").read()
    if len(stock) != 8388608:
        raise SystemExit("make_logo: stock logo must be 8 MiB, got %d"
                         % len(stock))
    if stock[8:12] != b"LOGO":
        raise SystemExit("make_logo: stock logo missing LOGO magic at +8")
    count, total = struct.unpack_from("<2I", stock, 512)
    offsets = struct.unpack_from("<%dI" % count, stock, 512 + 8)
    if offsets[0] != 368:
        raise SystemExit("make_logo: unexpected first offset %d" % offsets[0])
    slot0_abs = 512 + offsets[0]
    slot0_len = offsets[1] - offsets[0]
    # Sanity: slot 0 must be a zlib stream of exactly W*H*4 raw bytes.
    probe = zlib.decompressobj()
    raw0 = probe.decompress(stock[slot0_abs:slot0_abs + slot0_len])
    if len(raw0) != W * H * 4:
        raise SystemExit("make_logo: stock slot 0 raw is %d bytes, want %d"
                         % (len(raw0), W * H * 4))

    img = load_png_rgba(png_path) if png_path else render_default()
    if png_path:
        img.save(png_path + ".norm.png")  # normalized RGBA for reference
    raw = to_logo_bgra(img.tobytes())
    assert len(raw) == W * H * 4
    comp = zlib.compress(raw, 9)
    if len(comp) > slot0_len:
        raise SystemExit(
            "make_logo: compressed logo %d bytes exceeds stock slot %d; "
            "simplify the design (flat colors compress best)"
            % (len(comp), slot0_len))
    slot = comp + bytes(slot0_len - len(comp))
    out = stock[:slot0_abs] + slot + stock[slot0_abs + slot0_len:]
    assert len(out) == len(stock)
    assert out[:slot0_abs] == stock[:slot0_abs], "header/table changed!"
    assert out[slot0_abs + slot0_len:] == stock[slot0_abs + slot0_len:], \
        "images 1.. changed!"
    # Round-trip: the padded slot must inflate back to the chosen pixels.
    check = zlib.decompressobj()
    roundtrip = check.decompress(out[slot0_abs:slot0_abs + slot0_len])
    assert check.eof and roundtrip == raw, "slot 0 round-trip failed"

    with open(out_path, "wb") as f:
        f.write(out)
    print("make_logo: count=%d total=%d slot0@%d len=%d (stream %d bytes, "
          "padded %d)" % (count, total, slot0_abs, slot0_len,
                          len(comp), slot0_len - len(comp)))
    print("make_logo: wrote %s sha256=%s"
          % (out_path, hashlib.sha256(out).hexdigest()))


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--stock", required=True,
                    help="stock logo.img (8 MiB template, read-only)")
    ap.add_argument("--out", required=True, help="output logo image path")
    ap.add_argument("--png", default=None,
                    help="optional 1440x2560 PNG to use instead of the "
                         "built-in design (also saved normalized next to it)")
    ap.add_argument("--save-render", default=None,
                    help="also save the built-in design render as this PNG")
    args = ap.parse_args()
    if args.save_render and not args.png:
        render_default().save(args.save_render)
        print("make_logo: render saved to %s" % args.save_render)
    build(args.stock, args.out, args.png)


if __name__ == "__main__":
    main()
