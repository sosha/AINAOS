#!/bin/bash
# Unit test: logo-partition pixel format is BGRA8888 (#120).
#
# LK's logo blitter interprets logo-partition pixels as BGRA (u32
# 0xAARRGGBB little-endian), unlike the RGBA8888 framebuffer. Authoring
# orange (255,106,43) as RGBA therefore rendered BLUE on device. The fix
# (already in tools/make_logo.py + make_logo_charge.py) R/B-swaps every
# emitted slot stream via to_logo_bgra(); PIL previews stay RGB.
#
# This test proves the emitted byte order host-side:
#   1. unit: to_logo_bgra swaps R<->B, leaves greys/alpha alone;
#   2. source: make_logo_charge.py routes through the same helper;
#   3. end-to-end: a synthetic 8 MiB stock logo + all-orange PNG run
#      through make_logo.build(); the emitted slot-0 stream must
#      inflate to BGRA bytes (43,106,255,255) per pixel.
#   4. end-to-end charge build (#122): a synthetic 90-slot stock logo
#      run through make_logo_charge.build(); digit slots 51..83 must
#      inflate to 46x47 '%' / 30x46 digits with set-1 backgrounds pure
#      black and sets 2/3 orange (matching our wave fill), no stock
#      teal anywhere, header and untouched slot 87 unchanged.
# On-device colour confirmation remains under #137.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_logo120 =="

# Pillow is an undeclared host dependency (see requirements.txt);
# skip rather than fail the gate when it is absent (#144). CI
# installs python3-pil, so CI still runs the real assertions.
if ! python3 -c 'import PIL' 2>/dev/null; then
    echo "  SKIP: Pillow (PIL) not installed - see requirements.txt"
    echo "RESULT: SKIP (test_logo120 requires Pillow)"
    exit 0
fi

python3 - <<'PYEOF'
import importlib.util, struct, sys, zlib

def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod

ml = load("make_logo", "tools/make_logo.py")

# 1. unit checks on the swap helper (RGBA -> BGRA byte order)
raw = bytes([
    255, 106, 43, 255,   # brand orange
    128, 128, 128, 255,  # grey: must be invariant
    1, 2, 3, 4,          # arbitrary incl. alpha
    0, 0, 0, 0,          # transparent black
])
want = bytes([
    43, 106, 255, 255,
    128, 128, 128, 255,
    3, 2, 1, 4,
    0, 0, 0, 0,
])
got = ml.to_logo_bgra(raw)
assert got == want, "to_logo_bgra mismatch: %r != %r" % (got, want)
assert ml.to_logo_bgra(got) == raw, "swap must be an involution"
print("  ok: to_logo_bgra swaps R/B, greys+alpha invariant, involution")

# 2. charge tool routes through the same helper
src = open("tools/make_logo_charge.py").read()
assert "to_logo_bgra" in src, "make_logo_charge.py must use to_logo_bgra (#120)"
print("  ok: make_logo_charge.py emits via to_logo_bgra")

# 3. end-to-end against a synthetic stock logo
from PIL import Image
import io, os, tempfile

W, H = ml.W, ml.H
slot0_len = 0x80000                      # generous synthetic slot 0
stock = bytearray(8388608)
stock[8:12] = b"LOGO"
struct.pack_into("<2I", stock, 512, 2, 880 + slot0_len)   # count, total
struct.pack_into("<2I", stock, 512 + 8, 368, 368 + slot0_len)  # offsets
probe = zlib.compress(bytes(W * H * 4), 9)               # all-zero pixels
assert len(probe) <= slot0_len
stock[880:880 + len(probe)] = probe
stock[880 + len(probe):880 + slot0_len] = bytes(slot0_len - len(probe))

img = Image.new("RGBA", (W, H), (255, 106, 43, 255))     # all orange
tmp = tempfile.mkdtemp()
stock_path = os.path.join(tmp, "stock.img")
png_path = os.path.join(tmp, "orange.png")
out_path = os.path.join(tmp, "out.img")
open(stock_path, "wb").write(bytes(stock))
img.save(png_path)

ml.build(stock_path, out_path, png_path)

out = open(out_path, "rb").read()
assert out[:8] == stock[:8] and out[8:12] == b"LOGO", "header changed"
slot = out[880:880 + slot0_len]
d = zlib.decompressobj()
raw_out = d.decompress(slot)
assert d.eof and len(raw_out) == W * H * 4, "slot 0 must inflate fully"
px = raw_out[0:4]
assert px == bytes([43, 106, 255, 255]), \
    "first emitted pixel must be BGRA (43,106,255,255), got %r" % px
assert raw_out == ml.to_logo_bgra(img.tobytes()), "stream != swapped RGBA"
print("  ok: emitted slot stream is BGRA (orange -> 43,106,255,255)")

# 4 needs the full font set (Gucina + Welcome Darling + Lucida); on a
# checkout without them, skip the charge-build checks explicitly
# instead of failing the suite (#141).
_fonts_ok = True
for _cands in (ml.FONT_CANDIDATES_BOLD, ml.FONT_CANDIDATES_REG,
               ml.FONT_CANDIDATES_WELCOME, ml.FONT_CANDIDATES_LUCIDA):
    try:
        ml.find_font(_cands)
    except SystemExit:
        _fonts_ok = False
if not _fonts_ok:
    print("  skip: charge digit checks (Gucina/Welcome Darling/Lucida fonts not installed)")
    sys.exit(0)

# 4. charge build: digit overlay slots re-rendered per set (#122)
from collections import Counter

mc = load("make_logo_charge", "tools/make_logo_charge.py")

spans = ([0x20000]              # slot 0 (stage-0 probe + default render)
         + [0x20000]            # slot 1 full-size
         + [0x10000] * 49       # slots 2..50 square frames
         + [1024] * 33          # slots 51..83 digit glyphs
         + [0x10000] * 3        # slots 84,85,86
         + [0x1000]             # slot 87 (untouched)
         + [0x10000] * 2)       # slots 88,89
assert len(spans) == 90 and 880 + sum(spans) <= 8388608

offs = [368]
for s in spans[:-1]:
    offs.append(offs[-1] + s)
stock90 = bytearray(8388608)
stock90[8:12] = b"LOGO"
struct.pack_into("<2I", stock90, 512, 90, offs[-1] + spans[-1])
struct.pack_into("<90I", stock90, 520, *offs)
stock90[880:880 + len(probe)] = probe     # valid slot-0 stream for stage 1
stock90_path = os.path.join(tmp, "stock90.img")
charge_out = os.path.join(tmp, "charge.img")
open(stock90_path, "wb").write(bytes(stock90))

mc.build(stock90_path, charge_out, None)

out90 = open(charge_out, "rb").read()

def slot_raw90(i):
    a = 512 + offs[i]
    b = 512 + offs[i + 1] if i + 1 < 90 else 512 + offs[-1] + spans[-1]
    d = zlib.decompressobj()
    r = d.decompress(out90[a:b])
    assert d.eof, "slot %d must inflate fully" % i
    return r

# sizes + per-set backgrounds (emitted BGRA bytes)
assert len(slot_raw90(51)) == 46 * 47 * 4, "'%' set1 must be 46x47"
assert len(slot_raw90(52)) == 30 * 46 * 4, "'0' set1 must be 30x46"
assert tuple(slot_raw90(51)[0:4]) == (0, 0, 0, 255), "set1 '%' bg must be black"
assert tuple(slot_raw90(52)[0:4]) == (0, 0, 0, 255), "set1 digit bg must be black"
for i in (62, 63, 73, 74, 83):
    assert tuple(slot_raw90(i)[0:4]) == (43, 106, 255, 255), \
        "slot %d bg must be orange BGRA (over our wave fill)" % i
# no stock teal fill colour left in any digit slot
for i in range(51, 84):
    assert bytes([150, 198, 47, 255]) not in slot_raw90(i), \
        "slot %d still carries stock teal" % i
# glyphs differ by char ('8' carries more paper than '1')
paper = (232, 240, 243, 255)
fg1 = Counter(tuple(slot_raw90(53)[j:j+4]) for j in range(0, 30 * 46 * 4, 4))[paper]
fg8 = Counter(tuple(slot_raw90(60)[j:j+4]) for j in range(0, 30 * 46 * 4, 4))[paper]
assert fg8 > fg1 > 50, "digit glyphs must render (fg8=%d fg1=%d)" % (fg8, fg1)
# header + untouched slot 87 byte-identical
assert out90[:512] == bytes(stock90[:512]), "header changed"
a87 = 512 + offs[87]
assert out90[a87:a87 + spans[87]] == bytes(stock90[a87:a87 + spans[87]]), \
    "slot 87 must stay stock"
print("  ok: digit slots 51..83 re-rendered (set1 black bg, sets 2/3 orange, no teal)")

print("RESULT: PASS (logo slot streams are BGRA8888-swapped on emit #120; charge digit overlays re-rendered #122)")
PYEOF
