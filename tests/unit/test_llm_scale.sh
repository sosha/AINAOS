#!/bin/bash
# Unit test: scaled tiny-transformer presets (#67 scaling tranche).
#
# tools/gen_tiny_llm.py --scale {small,medium,large} builds deterministic
# models beyond the DIM=32 demo: the Python reference forward pass must
# produce finite logits of the right width, param counts must match the
# presets, and the emitted .bin blob header (dims + magic "AINA" +
# crc32(body)) and exact size must match the layout the NEON kernel reads
# (user/llm_neon.S now loads DIM/FFN/LAYERS/HEADS/VOCAB/MAX_SEQ from the
# header at runtime). On-device execution of the larger presets additionally
# needs runtime LYR_*/ST_* layout in the kernel — tracked on #67/#137.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_llm_scale =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# check_scale <name> <dim> <ffn> <layers> <heads> <vocab> <max_seq> <params>
check_scale() {
    local name=$1 dim=$2 ffn=$3 layers=$4 heads=$5 vocab=$6 seq=$7 params=$8
    local bin="$tmp/$name.bin" out
    out=$(python3 tools/gen_tiny_llm.py --scale "$name" --bin "$bin" 2>&1) \
        && ok "$name: generated" || bad "$name: generation failed ($out)"

    echo "$out" | grep -qF "scale-ok params=$params dim=$dim ffn=$ffn layers=$layers heads=$heads vocab=$vocab max_seq=$seq" \
        && ok "$name: reference forward finite, params=$params" \
        || bad "$name: scale-ok line mismatch: $out"

    python3 - "$bin" "$dim" "$ffn" "$layers" "$heads" "$vocab" "$seq" <<'PY' \
        && ok "$name: blob header/size/CRC match layout" \
        || bad "$name: blob header/size/CRC mismatch"
import struct, sys, zlib
path, dim, ffn, layers, heads, vocab, seq = sys.argv[1], *map(int, sys.argv[2:])
data = open(path, "rb").read()
hdr = struct.unpack("<8I", data[:32])
d, f, l, h, v, s, magic, crc = hdr
assert (d, f, l, h, v, s) == (dim, ffn, layers, heads, vocab, seq), hdr
assert magic == 0x41494E41, hex(magic)  # "AINA"
assert (zlib.crc32(data[32:]) & 0xFFFFFFFF) == crc, "crc mismatch"
per_layer = dim*4 + 4*(dim*dim + dim*4) + dim*4 + (ffn*dim + ffn*4) + (dim*ffn + dim*4) + (ffn*dim + ffn*4)
expected = 32 + vocab*dim + vocab*4 + layers*per_layer + dim*4 + vocab*dim + vocab*4
assert len(data) == expected, f"size {len(data)} != {expected}"
PY
}

check_scale small  64  128 4 4 128 48 180224
check_scale medium 128 256 6 8 128 48 1015808
check_scale large  256 512 8 8 128 48 5308416

# Demo model must be untouched by the scale machinery.
python3 tools/gen_tiny_llm.py --verify >"$tmp/demo.log" 2>&1 \
    && grep -qF "top_tok= 65 ('A')" "$tmp/demo.log" \
    && ok "demo: calibrated verify still passes" \
    || bad "demo: verify regressed"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (scaled LLM presets: reference math, params, blob layout #67)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
