#!/usr/bin/env python3
"""Inspect GGUF v2/v3 model headers, metadata, and exact tensor quantization types.

Usage:
    python3 tools/inspect_gguf.py path/to/model.gguf [...]
"""

from __future__ import annotations

import struct
import sys
from collections import Counter
from pathlib import Path

GGML_TYPES = {
    0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 6: "Q5_0", 7: "Q5_1",
    8: "Q8_0", 9: "Q8_1", 10: "Q2_K", 11: "Q3_K", 12: "Q4_K", 13: "Q5_K",
    14: "Q6_K", 15: "Q8_K", 16: "IQ2_XXS", 17: "IQ2_XS", 18: "IQ3_XXS",
    19: "IQ1_S", 20: "IQ4_NL", 21: "IQ3_S", 22: "IQ2_S", 23: "IQ4_XS",
    24: "I8", 25: "I16", 26: "I32", 27: "I64", 28: "F64", 29: "IQ1_M",
    30: "BF16",
}

VAL_FMT = {
    0: ("B", 1), 1: ("b", 1), 2: ("H", 2), 3: ("h", 2),
    4: ("I", 4), 5: ("i", 4), 6: ("f", 4), 7: ("?", 1),
    10: ("Q", 8), 11: ("q", 8), 12: ("d", 8),
}


def read_str(f) -> str:
    (n,) = struct.unpack("<Q", f.read(8))
    return f.read(n).decode("utf-8", errors="replace")


def read_val(f, vtype: int, keep_large: bool = False):
    if vtype == 8:
        return read_str(f)
    if vtype == 9:
        et, count = struct.unpack("<IQ", f.read(12))
        if keep_large or count <= 8:
            return [read_val(f, et, False) for _ in range(count)]
        # Skip large arrays quickly (e.g. vocab lists)
        if et in VAL_FMT:
            f.seek(VAL_FMT[et][1] * count, 1)
        elif et == 8:
            for _ in range(count):
                (n,) = struct.unpack("<Q", f.read(8))
                f.seek(n, 1)
        else:
            for _ in range(count):
                read_val(f, et, False)
        return f"<array[{count}] of type {et}>"
    fmt, size = VAL_FMT[vtype]
    return struct.unpack("<" + fmt, f.read(size))[0]


def inspect(path: Path) -> None:
    print(f"=== {path.name} ({path.stat().st_size / (1024 * 1024):.2f} MiB) ===")
    with path.open("rb") as f:
        magic = f.read(4)
        if magic != b"GGUF":
            print(f"  NOT GGUF: magic={magic!r}")
            return
        version, n_tensors, n_kv = struct.unpack("<IQQ", f.read(20))
        print(f"  version={version} tensors={n_tensors} kv={n_kv}")
        meta = {}
        for _ in range(n_kv):
            k = read_str(f)
            (vt,) = struct.unpack("<I", f.read(4))
            meta[k] = read_val(f, vt)
        interesting = [
            "general.architecture", "general.name", "general.file_type",
            "tokenizer.ggml.model", "tokenizer.ggml.pre",
            "tokenizer.ggml.bos_token_id", "tokenizer.ggml.eos_token_id",
            "tokenizer.ggml.tokens",
        ]
        arch = meta.get("general.architecture", "")
        for p in ("block_count", "context_length", "embedding_length",
                  "feed_forward_length", "attention.head_count",
                  "attention.head_count_kv", "attention.key_length",
                  "attention.sliding_window", "attention.layer_norm_rms_epsilon",
                  "rope.freq_base"):
            interesting.append(f"{arch}.{p}")
        for k in interesting:
            if k in meta:
                print(f"  {k}: {meta[k]}")

        qcounts: Counter[str] = Counter()
        sample_names: list[str] = []
        for i in range(n_tensors):
            name = read_str(f)
            (ndims,) = struct.unpack("<I", f.read(4))
            dims = struct.unpack(f"<{ndims}Q", f.read(8 * ndims))
            ttype, offset = struct.unpack("<IQ", f.read(12))
            tname = GGML_TYPES.get(ttype, f"TYPE_{ttype}")
            qcounts[tname] += 1
            if i < 12:
                sample_names.append(f"{name} {dims} {tname}")
        print(f"  quant_types: {dict(qcounts.most_common())}")
        print(f"  first tensors:")
        for s in sample_names:
            print(f"    {s}")
    print()


def main(argv: list[str]) -> int:
    for arg in argv[1:]:
        inspect(Path(arg))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
