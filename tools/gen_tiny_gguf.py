#!/usr/bin/env python3
"""Generate a tiny valid GGUF v3 fixture (Q4_K / Q5_0 / Q8_0 / Q6_K / F32).

Produces a deterministic, minimal (< 4 KiB) GGUF v3 file usable both as:
  1. A fast CI parser/loader test fixture (`tests/fixtures/tiny.gguf`).
  2. An embedded assembly `.incbin` fallback model skeleton for boot.img.

Usage:
    python3 tools/gen_tiny_gguf.py --out build/tiny_fixture.gguf
"""

from __future__ import annotations

import argparse
import struct
from pathlib import Path

GGUF_MAGIC = b"GGUF"
GGUF_VERSION = 3
ALIGN = 32

GGUF_TYPE_UINT32 = 4
GGUF_TYPE_FLOAT32 = 6
GGUF_TYPE_STRING = 8

GGML_TYPE_F32 = 0
GGML_TYPE_Q5_0 = 6
GGML_TYPE_Q8_0 = 8
GGML_TYPE_Q4_K = 12
GGML_TYPE_Q6_K = 14


def pack_str(s: str) -> bytes:
    b = s.encode("utf-8")
    return struct.pack("<Q", len(b)) + b


def kv_str(k: str, v: str) -> bytes:
    return pack_str(k) + struct.pack("<I", GGUF_TYPE_STRING) + pack_str(v)


def kv_u32(k: str, v: int) -> bytes:
    return pack_str(k) + struct.pack("<II", GGUF_TYPE_UINT32, v)


def kv_f32(k: str, v: float) -> bytes:
    return pack_str(k) + struct.pack("<If", GGUF_TYPE_FLOAT32, v)


def align_pad(n: int, align: int = ALIGN) -> bytes:
    rem = n % align
    return b"" if rem == 0 else b"\x00" * (align - rem)


def build_tiny_gguf() -> bytes:
    kvs = [
        kv_str("general.architecture", "gemma3"),
        kv_str("general.name", "stoundi-tiny-fixture"),
        kv_u32("gemma3.block_count", 1),
        kv_u32("gemma3.embedding_length", 32),
        kv_u32("gemma3.feed_forward_length", 64),
        kv_f32("gemma3.attention.layer_norm_rms_epsilon", 1e-6),
    ]
    # Include one small tensor of each of the 5 real quant types.
    tensors = [
        ("output_norm.weight", (32,), GGML_TYPE_F32, 32 * 4),
        ("token_embd.weight", (32, 1), GGML_TYPE_Q8_0, 34),
        ("blk.0.attn_q.weight", (32, 1), GGML_TYPE_Q5_0, 22),
        ("blk.0.attn_output.weight", (256, 1), GGML_TYPE_Q4_K, 144),
        ("blk.0.ffn_down.weight", (256, 1), GGML_TYPE_Q6_K, 210),
    ]

    buf = bytearray()
    buf += GGUF_MAGIC
    buf += struct.pack("<IQQ", GGUF_VERSION, len(tensors), len(kvs))
    for kv in kvs:
        buf += kv

    data_off = 0
    for name, dims, ttype, nbytes in tensors:
        buf += pack_str(name)
        buf += struct.pack("<I", len(dims))
        for d in dims:
            buf += struct.pack("<Q", d)
        buf += struct.pack("<IQ", ttype, data_off)
        data_off += nbytes + len(align_pad(nbytes))

    buf += align_pad(len(buf))
    for _, _, _, nbytes in tensors:
        buf += b"\x00" * nbytes
        buf += align_pad(nbytes)
    return bytes(buf)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    data = build_tiny_gguf()
    out.write_bytes(data)
    print(f"gen_tiny_gguf: wrote {len(data)} bytes -> {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
