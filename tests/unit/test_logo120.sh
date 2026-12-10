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
# On-device colour confirmation remains under #137.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_logo120 =="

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

print("RESULT: PASS (logo slot streams are BGRA8888-swapped on emit #120)")
PYEOF
