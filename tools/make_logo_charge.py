#!/usr/bin/env python3
"""Build a fully-branded MT6795 logo partition: boot splash + charge/off-mode screens.

Extends tools/make_logo.py (which replaces slot 0) to the remaining slots
LK uses outside a normal boot, reverse-engineered from the stock backup
(backups/stock-20261130/logo.img).  Slot map (1440x2560 full-size slots are
RGBA8888; 856x856 slots are the square charge-mode screens LK centers):

  slot 0      normal-boot splash (white BLU wordmark on stock)
  slot 1      second full-size logo ("BLU / BOLD LIKE US / android")
  slot 2      856x856 "battery full" frame (filled circle + baked "100%")
  slots 3..50 856x856 charging animation: 4 fill bands x 12 wave frames
              (band fill measured from stock: ~8% / 21% / 65% / 93% area)
  slots 51..83 30x46 digit glyphs 0-9 + %, three color sets (LK overlays
              the percentage on the wave frames). Re-rendered in Gucina white on
               backgrounds matched to OUR frames: set 1 pure black (digits
               over the unfilled region), sets 2/3 orange (digits over the
               wave fill). Stock sets 2/3 used the stock teal fill the same
               way; leaving them stock would patch #131313/teal rectangles
               over our frames.
  slot 84     856x856 over-voltage warning ("please disconnect charger")
  slot 85     856x856 "charging" bolt screen
  slot 86     856x856 "Power is low" bolt screen
  slot 87     full-size near-black (max channel 40): left stock
  slots 88/89 856x856 "charging paused, battery temperature too low/high"

This tool splices AINAOS-styled replacements (ink background, orange slab
accents, Gucina type) into slots 0, 1, 2, 3..50, 51..83, 84, 85, 86, 88, 89.
Each new zlib stream is zero-padded to the stock slot length, so the
header, the 90-image offset table, slot 87 and all untouched bytes stay
identical.  Flash with:  fastboot flash logo build/logo-ainaos-charge.img
Restore with the stock backup.  Note: slot semantics for 1 and 87 are
inferred from content; verify on hardware (see docs/hardware/boot-logo.md).

Usage (WSL python3, needs Pillow + Gucina TTFs like make_logo.py):
  python3 tools/make_logo_charge.py --stock backups/stock-20261130/logo.img \\
      --out build/logo-ainaos-charge.img [--preview-dir build/charge-preview]
"""

import argparse
import hashlib
import math
import os
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_logo  # noqa: E402

W, H = 1440, 2560
S = 856                      # square charge-frame size
INK = make_logo.INK
PAPER = make_logo.PAPER
MUTED = make_logo.MUTED
ORANGE = make_logo.ORANGE
# Pure black, not COL_INK: LK centres the 856x856 frame on a black panel,
# so any non-black frame background shows as a visible square (#122).
FRAME_BG = (0, 0, 0, 255)
# Digit-overlay backgrounds per set (#122): LK picks a set whose opaque
# glyph background blends with whatever is behind the digits. Stock set 1
# sits over the unfilled (black) region on #131313; stock sets 2/3 sit
# over the teal wave fill on that fill colour. Ours: black, then orange.
DIGIT_SET_BG = [FRAME_BG, ORANGE, ORANGE]
DIGIT_FG = PAPER
GREEN = (46, 204, 113, 255)   # "fully charged" bolt (owner request 2026-12-13)
DIGIT_CHARS = ["%"] + [str(d) for d in range(10)]  # identified from stock slots 51..61
RING = (70, 70, 70, 255)
CX, CY, R = S // 2, S // 2, 330   # charge circle geometry (stock: ~92..758 bbox)
BAND_LEVELS = [0.10, 0.25, 0.55, 0.85]  # wave height, fraction of diameter from bottom


def fonts():
    from PIL import ImageFont

    fb = make_logo.find_font(make_logo.FONT_CANDIDATES_BOLD)
    fr = make_logo.find_font(make_logo.FONT_CANDIDATES_REG)
    return fb, fr


def _text(d, xy, s, font, fill, anchor="mm"):
    d.text(xy, s, font=font, fill=fill, anchor=anchor)


def wave_frame(band, frame_in_band):
    """One 856x856 charging frame: ink bg, ring, orange wave fill, brand tile."""
    from PIL import Image, ImageDraw

    img = Image.new("RGBA", (S, S), FRAME_BG)
    d = ImageDraw.Draw(img)
    # faint outer ring (stock frames have one)
    d.ellipse([CX - R - 26, CY - R - 26, CX + R + 26, CY + R + 26],
              outline=RING, width=4)
    # wave fill clipped to the circle
    level = BAND_LEVELS[band]
    y_level = (CY + R) - level * 2 * R
    phase = frame_in_band * (2.0 * math.pi / 12.0)
    amp, wavelength = 14.0, 560.0
    pts = []
    for x in range(CX - R, CX + R + 1, 8):
        y = y_level - amp * math.sin(2.0 * math.pi * (x - (CX - R)) / wavelength + phase)
        pts.append((x, y))
    overlay = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    od = ImageDraw.Draw(overlay)
    poly = [(CX - R, CY + R + 4)] + pts + [(CX + R, CY + R + 4)]
    od.polygon(poly, fill=ORANGE)
    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).ellipse([CX - R, CY - R, CX + R, CY + R], fill=255)
    img.paste(overlay, (0, 0), mask)
    d = ImageDraw.Draw(img)
    # brand tile above center (percent digits overlay near center in LK)
    t = 22
    d.rectangle([CX - t, CY - 120 - t, CX + t, CY - 120 + t], fill=ORANGE)
    return img


def full_frame():
    """Slot 2: battery-full frame — filled orange circle, ink '100%'."""
    from PIL import Image, ImageDraw, ImageFont

    fb_path, _ = fonts()
    f = ImageFont.truetype(fb_path, 120)
    img = Image.new("RGBA", (S, S), FRAME_BG)
    d = ImageDraw.Draw(img)
    d.ellipse([CX - R - 26, CY - R - 26, CX + R + 26, CY + R + 26],
              outline=RING, width=4)
    d.ellipse([CX - R, CY - R, CX + R, CY + R], fill=ORANGE)
    t = 22
    d.rectangle([CX - t, CY - 150 - t, CX + t, CY - 150 + t], fill=INK)
    _text(d, (CX, CY + 30), "100%", f, INK)
    return img


def bolt(d, cx, cy, h, fill):
    w = h * 0.42
    pts = [(cx + w * 0.45, cy - h / 2), (cx - w * 0.55, cy + h * 0.12),
           (cx - w * 0.05, cy + h * 0.12), (cx - w * 0.45, cy + h / 2),
           (cx + w * 0.55, cy - h * 0.12), (cx + w * 0.05, cy - h * 0.12)]
    d.polygon(pts, fill=fill)


def bolt_screen(caption, with_circle, fill=None):
    """Slots 85/86: bolt + caption on ink. `caption` may be a list of lines."""
    from PIL import Image, ImageDraw, ImageFont

    if fill is None:
        fill = ORANGE
    _, fr_path = fonts()
    lines = caption if isinstance(caption, (list, tuple)) else [caption]
    # Stock slot 85 is only 13856 compressed bytes; a two-line caption at
    # 52 px overflows it, so multi-line captions use a smaller size/spacing.
    size = 52 if len(lines) == 1 else 40
    step = 62 if len(lines) == 1 else 50
    f = ImageFont.truetype(fr_path, size)
    img = Image.new("RGBA", (S, S), FRAME_BG)
    d = ImageDraw.Draw(img)
    if with_circle:
        d.ellipse([CX - R - 26, CY - R - 26, CX + R + 26, CY + R + 26],
                  outline=RING, width=4)
        d.ellipse([CX - R, CY - R, CX + R, CY + R], outline=(90, 90, 90, 255), width=5)
    bolt(d, CX, CY - 70 if len(lines) > 1 else CY - 60, 300, fill)
    y = CY + 140 if len(lines) > 1 else CY + 160
    for line in lines:
        _text(d, (CX, y), line, f, PAPER)
        y += step
    return img


def warning_screen(lines):
    """Slots 84/88/89: filled orange circle, ink '!', ink caption lines."""
    from PIL import Image, ImageDraw, ImageFont

    fb_path, fr_path = fonts()
    f_bang = ImageFont.truetype(fb_path, 260)
    f_cap = ImageFont.truetype(fr_path, 40)
    img = Image.new("RGBA", (S, S), FRAME_BG)
    d = ImageDraw.Draw(img)
    d.ellipse([CX - R - 26, CY - R - 26, CX + R + 26, CY + R + 26],
              outline=RING, width=4)
    d.ellipse([CX - R, CY - R, CX + R, CY + R], fill=ORANGE)
    _text(d, (CX, CY - 130), "!", f_bang, INK)
    y = CY + 120
    for line in lines:
        _text(d, (CX, y), line, f_cap, INK)
        y += 56
    return img


def digit_glyph(ch, w, h, bg):
    """One LK %-overlay glyph: Gucina char fitted into a w*h cell on bg."""
    from PIL import Image, ImageDraw, ImageFont

    fb_path, _ = fonts()
    f = ImageFont.truetype(fb_path, 96)
    tmp = Image.new("RGBA", (200, 160), (0, 0, 0, 0))
    ImageDraw.Draw(tmp).text((100, 80), ch, font=f, fill=(255, 255, 255, 255),
                              anchor="mm")
    bbox = tmp.getbbox()
    glyph = tmp.crop(bbox) if bbox else tmp
    maxw, maxh = w - 4, h - 4
    scale = min(maxw / glyph.width, maxh / glyph.height)
    nw = max(1, int(glyph.width * scale))
    nh = max(1, int(glyph.height * scale))
    glyph = glyph.resize((nw, nh), Image.LANCZOS)
    # Quantize alpha to 3 levels: full AA costs ~1000-1600 compressed
    # bytes, but stock digit slots are only 204-680 B (the splice pads to
    # the stock span and cannot grow it). 3 levels keep a soft edge step
    # at ~100-340 B — inside every slot budget with margin.
    alpha = glyph.split()[3].point(lambda v: 0 if v < 64 else (128 if v < 192 else 255))
    img = Image.new("RGBA", (w, h), bg)
    paper = Image.new("RGBA", (nw, nh), DIGIT_FG)
    img.paste(paper, ((w - nw) // 2, (h - nh) // 2), alpha)
    return img


def slot_images():
    """Return {slot_index: PIL image} for every slot we replace (except 0)."""
    imgs = {1: make_logo.render_default(), 2: full_frame()}
    for band in range(4):
        for f in range(12):
            imgs[3 + band * 12 + f] = wave_frame(band, f)
    # Digit overlay sets (#122): slot 51+s*11 is '%' (46x47), then '0'..'9'.
    for s in range(3):
        bg = DIGIT_SET_BG[s]
        for j, ch in enumerate(DIGIT_CHARS):
            gw, gh = (46, 47) if ch == "%" else (30, 46)
            imgs[51 + s * 11 + j] = digit_glyph(ch, gw, gh, bg)
    imgs[84] = warning_screen(["Over-voltage:", "please disconnect", "the charger"])
    # Owner request 2026-12-13: at 100% LK shows this bolt frame, so it must
    # say so instead of "charging" — green bolt, all-lowercase caption.
    imgs[85] = bolt_screen(["fully charged", "disconnect from charger"],
                           with_circle=False, fill=GREEN)
    imgs[86] = bolt_screen("Power is low", with_circle=True)
    imgs[88] = warning_screen(["charging paused.", "Battery temperature", "is too low."])
    imgs[89] = warning_screen(["charging paused.", "Battery temperature", "is too high."])
    return imgs


EXPECTED_RAW = {1: (W, H)}
for _i in range(2, 51):
    EXPECTED_RAW[_i] = (S, S)
for _i in range(51, 84):
    EXPECTED_RAW[_i] = (46, 47) if (_i - 51) % 11 == 0 else (30, 46)
for _i in (84, 85, 86, 88, 89):
    EXPECTED_RAW[_i] = (S, S)


def build(stock_path, out_path, preview_dir):
    # Stage 1: slot 0 via make_logo's own splice (asserts + round-trip).
    stage0 = out_path + ".stage0.img"
    make_logo.build(stock_path, stage0, "BRAND/splash-beta.png", ink=True)
    data = bytearray(open(stage0, "rb").read())
    os.remove(stage0)
    stock = open(stock_path, "rb").read()
    if bytes(data[:880]) != stock[:880]:
        raise SystemExit("make_logo_charge: stage-0 header/table changed!")

    count, total = struct.unpack_from("<2I", stock, 512)
    offsets = struct.unpack_from("<%dI" % count, stock, 512 + 8)

    def slot_span(i):
        a = 512 + offsets[i]
        b = 512 + offsets[i + 1] if i + 1 < count else 512 + total
        return a, b

    imgs = slot_images()
    for idx in sorted(imgs):
        img = imgs[idx]
        ew, eh = EXPECTED_RAW[idx]
        if img.size != (ew, eh):
            raise SystemExit("slot %d: size %s, want %s" % (idx, img.size, (ew, eh)))
        raw = make_logo.to_logo_bgra(img.tobytes())   # LK logo blitter is BGRA (#120)
        comp = zlib.compress(raw, 9)
        a, b = slot_span(idx)
        if len(comp) > b - a:
            raise SystemExit("slot %d: compressed %d exceeds stock slot %d"
                             % (idx, len(comp), b - a))
        data[a:b] = comp + bytes(b - a - len(comp))
        # round-trip check on the spliced bytes
        chk = zlib.decompressobj()
        back = chk.decompress(bytes(data[a:b]))
        assert chk.eof and back == raw, "slot %d round-trip failed" % idx
        if preview_dir:
            img.save(os.path.join(preview_dir, "slot%02d.png" % idx))
        print("slot %2d: stream %6d bytes (slot %6d, padded %6d)"
              % (idx, len(comp), b - a, b - a - len(comp)))

    # Every byte outside slots 0..2,3..50,84,85,86,88,89 must match stock,
    # except slot 0 which stage-1 already replaced inside its own span.
    touched = set(imgs) | {0}
    for i in range(count):
        if i in touched:
            continue
        a, b = slot_span(i)
        assert bytes(data[a:b]) == stock[a:b], "slot %d unexpectedly changed" % i
    assert bytes(data[:512]) == stock[:512]
    assert bytes(data[512:880]) == stock[512:880]
    assert len(data) == len(stock)

    with open(out_path, "wb") as f:
        f.write(bytes(data))
    print("make_logo_charge: wrote %s sha256=%s"
          % (out_path, hashlib.sha256(bytes(data)).hexdigest()))


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--stock", required=True, help="stock logo.img (8 MiB template, read-only)")
    ap.add_argument("--out", required=True, help="output logo image path")
    ap.add_argument("--preview-dir", default=None,
                    help="optional dir to save per-slot preview PNGs")
    args = ap.parse_args()
    if args.preview_dir:
        os.makedirs(args.preview_dir, exist_ok=True)
    build(args.stock, args.out, args.preview_dir)


if __name__ == "__main__":
    main()
