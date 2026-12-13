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

Without --png, the built-in AINAOS splash is rendered following
BRAND/splash.png (v4): an "ø" mark above the lowercase wordmark
("aina" in Gucina Bold, "os" in Gucina Regular on a shared baseline),
the lowercase tagline "aina is not an os" below-right, and a handwritten
red correction — "just" in Welcome Darling with a Lucida Handwriting
Italic "^" caret pointing into the tagline.  The mockup is dark-on-white
(AINA pure black, OS/tagline/mark a softer #1E1E1E, annotation #C12127);
on the dark ink background the shading inverts by role: "aina" takes the
brightest (paper) tone, "os"/tagline/mark the muted one, and the red
annotation stays #C12127.

Pixel format: LK's logo blitter treats logo-partition pixels as BGRA8888
(u32 0xAARRGGBB little-endian), while this tool renders intended RGB.
Every stream is therefore R/B-swapped on emit (issue #120); previews and
round-trip checks keep the intended colours.
Requires Pillow (PIL), the Gucina TTFs, Welcome Darling (annotation) and
Lucida Handwriting Italic (LHANDW.TTF, caret).  Search order per weight:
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
RED = (193, 33, 39, 255)       # splash annotation red #C12127 (BRAND v4)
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
FONT_CANDIDATES_WELCOME = [
    os.environ.get("AINAOS_WELCOME_DARLING", ""),
    _WIN_FONTS + "/Welcome Darling.otf",
    _WIN_FONTS + "/Welcome Darling.ttf",
    "/usr/share/fonts/truetype/welcome/WelcomeDarling.otf",
]
FONT_CANDIDATES_LUCIDA = [
    os.environ.get("AINAOS_LUCIDA_HAND", ""),
    "/mnt/c/Windows/Fonts/LHANDW.TTF",
    _WIN_FONTS + "/LHANDW.TTF",
    "/usr/share/fonts/truetype/lucida/LHANDW.TTF",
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

    def text_layer(text, font, fill):
        # Render on a generous canvas, cropped tight to the ink.
        lay = Image.new("RGBA", (2200, 900), (0, 0, 0, 0))
        ImageDraw.Draw(lay).text((40, 40), text, font=font, fill=fill)
        return lay.crop(lay.getchannel("A").getbbox())

    f_bold = ImageFont.truetype(find_font(FONT_CANDIDATES_BOLD), 382)
    f_reg = ImageFont.truetype(find_font(FONT_CANDIDATES_REG), 382)
    f_mark = ImageFont.truetype(find_font(FONT_CANDIDATES_REG), 297)
    f_cap = ImageFont.truetype(find_font(FONT_CANDIDATES_REG), 72)
    f_just = ImageFont.truetype(find_font(FONT_CANDIDATES_WELCOME), 52)
    f_caret = ImageFont.truetype(find_font(FONT_CANDIDATES_LUCIDA), 68)

    # "ø" mark (BRAND/splash.png v4): ink box x640..799 y747..958, OS tone.
    img.alpha_composite(text_layer("ø", f_mark, MUTED), (640, 747))

    # Wordmark: "aina" Gucina Bold (paper, the bright half) + "os" Gucina
    # Regular (muted), shared baseline; demo ink box x132..1339, baseline
    # ink bottom y1430.  The mockup's x-height (248 px) runs ~1.16x
    # FreeType's at the width-matched size, so the layer is stretched
    # vertically to the demo's proportions.
    wm = Image.new("RGBA", (2600, 800), (0, 0, 0, 0))
    d = ImageDraw.Draw(wm)
    d.text((20, 500), "aina", font=f_bold, fill=PAPER, anchor="ls")
    d.text((20 + f_bold.getlength("aina"), 500), "os", font=f_reg,
           fill=MUTED, anchor="ls")
    wm = wm.crop(wm.getchannel("A").getbbox())
    # Stretch so the measured body band (x-height, below the i-dot)
    # matches the mockup's 248 px on any FreeType version (#141).
    alpha = wm.getchannel("A")
    apx = alpha.load()
    ink_rows = [y for y in range(wm.height)
                if any(apx[x, y] for x in range(0, wm.width, 4))]
    bands = []
    bstart = bprev = ink_rows[0]
    for y in ink_rows[1:]:
        if y - bprev > 3:
            bands.append((bstart, bprev))
            bstart = y
        bprev = y
    bands.append((bstart, bprev))
    body_h = max(b - a + 1 for a, b in bands)
    wm = wm.resize((wm.width, round(wm.height * 248 / body_h)),
                   Image.BICUBIC)
    img.alpha_composite(wm, (1339 - wm.width + 1, 1430 - wm.height + 1))

    # Lowercase tagline below-right of the wordmark (demo ink x790..1320,
    # top y1436), OS tone.
    img.alpha_composite(text_layer("aina is not an os", f_cap, MUTED),
                        (790, 1436))

    # Handwritten red correction (#C12127): "just" in Welcome Darling
    # tucked under the "os"; "^" in Lucida Handwriting Italic pointing
    # into the tagline between "not" and "an" (demo ink boxes below).
    img.alpha_composite(text_layer("just", f_just, RED), (1103, 1384))
    img.alpha_composite(text_layer("^", f_caret, RED), (1110, 1486))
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


# On-device splash is dark-on-ink; the mockups in BRAND/ are dark-on-white.
# ping_ink() re-roles a light mockup onto the ink palette (white bg -> INK,
# dark glyphs -> PAPER, mid tones -> MUTED) and keeps the brand red
# annotation red, so a PNG can be used directly without a white flash.
INK_RGB = INK[:3]
PAPER_RGB = PAPER[:3]
MUTED_RGB = MUTED[:3]
RED_RGB = RED[:3]


def png_to_ink(img):
    """Re-role a dark-on-white mockup onto the on-device ink palette."""
    from PIL import Image, ImageChops, ImageOps

    rgb = img.convert("RGB")
    luma = rgb.convert("L")
    # text (dark, luma ~0) -> PAPER; background (white, luma ~255) -> INK
    body = ImageOps.colorize(ImageOps.invert(luma), black=INK_RGB,
                             white=PAPER_RGB, mid=MUTED_RGB)
    # brand-red annotation (r >> g,b) is kept as-is
    r, g, b = rgb.split()
    mask = ImageChops.darker(ImageChops.subtract(r, g),
                             ImageChops.subtract(r, b))
    mask = mask.point(lambda v: 255 if v > 60 else 0)
    mask = ImageChops.multiply(mask, img.split()[3])
    red = Image.new("RGB", img.size, RED_RGB)
    body = Image.composite(red, body, mask)
    out = body.convert("RGBA")
    out.putalpha(img.split()[3])
    return out


def build(stock_path, out_path, png_path, ink=False):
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
    if png_path and ink:
        img = png_to_ink(img)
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
    ap.add_argument("--png-ink", action="store_true",
                    help="re-role the supplied --png mockup onto the dark "
                         "ink palette (white bg -> ink) instead of using it "
                         "verbatim")
    ap.add_argument("--save-render", default=None,
                    help="also save the built-in design render as this PNG")
    args = ap.parse_args()
    if args.save_render and not args.png:
        render_default().save(args.save_render)
        print("make_logo: render saved to %s" % args.save_render)
    build(args.stock, args.out, args.png, args.png_ink)


if __name__ == "__main__":
    main()
