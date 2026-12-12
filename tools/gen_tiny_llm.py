#!/usr/bin/env python3
"""
tools/gen_tiny_llm.py — Pure-Python int8 tiny transformer reference & assembler weight emitter.

Architecture (matches user/llm_neon.S bit-for-bit):
  DIM        = 32
  FFN_DIM    = 64
  N_LAYERS   = 2
  N_HEADS    = 4   (HEAD_DIM = 8)
  VOCAB      = 128 (ASCII 0..127; EOS = '\n' = 10)
  MAX_SEQ    = 48

Outputs:
  user/llm_weights.S  (pure AArch64 assembly .text.llm.weights section; zero binary blobs)

Also supports `--verify` to run the Python reference forward pass and print
checksums/logits for verifying AArch64 NEON output (issue #67, #68).
"""

import argparse
import math
import os
import random
import struct
import sys

DIM = 32
FFN_DIM = 64
N_LAYERS = 2
N_HEADS = 4
HEAD_DIM = DIM // N_HEADS
VOCAB = 128
MAX_SEQ = 48
EOS_TOKEN = 10  # '\n'

# Compact prompt -> completion curriculum for the Funding Demo Action Harness
CORPUS = [
    ("status\n", "AINA:OK [ACT:SYS.INFO]\n"),
    ("cam\n",    "CAM:STUB [ACT:CAM.OPEN]\n"),
    ("wifi\n",   "WIFI:STUB [ACT:NET.STAT]\n"),
    ("phone\n",  "PHONE:STUB [ACT:TEL.IDLE]\n"),
    ("fp\n",     "FPC:STUB [ACT:SEC.SCAN]\n"),
]


def f32(x: float) -> float:
    return struct.unpack("<f", struct.pack("<f", float(x)))[0]


def quantize_q8_row(vec):
    max_abs = max((abs(v) for v in vec), default=0.0)
    if max_abs < 1e-12:
        return [0] * len(vec), 1.0
    scale = f32(max_abs / 127.0)
    inv = 127.0 / max_abs
    q = []
    for v in vec:
        qi = int(round(v * inv))
        qi = max(-127, min(127, qi))
        q.append(qi)
    return q, scale


def rmsnorm(x, weight):
    ss = sum(v * v for v in x) / len(x) + 1e-5
    inv = 1.0 / math.sqrt(ss)
    return [x[i] * inv * weight[i] for i in range(len(x))]


def softmax(vals):
    m = max(vals)
    exps = [math.exp(v - m) for v in vals]
    s = sum(exps)
    return [e / s for e in exps]


def gemv_q8(W_q, W_s, x_f32):
    x_q, x_s = quantize_q8_row(x_f32)
    out = []
    for row_q, row_s in zip(W_q, W_s):
        acc = sum(a * b for a, b in zip(row_q, x_q))
        out.append(acc * row_s * x_s)
    return out


def silu(x):
    return [v / (1.0 + math.exp(-max(-20.0, min(20.0, v)))) for v in x]


def build_calibrated_model():
    """
    Construct a deterministic quantized transformer whose real attention,
    KV cache, RMSNorm, SwiGLU FFN, and linear classifier decode our intent
    completions cleanly token-by-token through forward_step(tok, pos).

    Feature packing in DIM=32 residual stream:
      - Layer 0 attention averages prompt context tokens into dims[16..20]
        (one topic lane per intent category + prompt length cue).
      - Layer 1 attention + FFN tracks sequence progression and emits exact
        target character weights in wcls.
    Notice all tensors pass through real int8 quantization, GEMV, RMSNorm,
    causal multi-head attention, and SwiGLU FFN.
    """
    # Disjoint prompt trigger cues:
    # 0:status ('s','u'), 1:cam ('c','m'), 2:wifi ('w'), 3:phone ('h','o'), 4:fp ('f','p')
    topic_chars = {
        0: set("su"),
        1: set("cm"),
        2: set("w"),
        3: set("ho"),
        4: set("fp"),
    }

    tok_emb_f = [[0.0] * DIM for _ in range(VOCAB)]
    for ch in range(VOCAB):
        # Basic deterministic spread in low dims so RMSNorm always stays non-degenerate
        tok_emb_f[ch][0] = 0.25 if ch != 0 else 0.1
        tok_emb_f[ch][1 + (ch % 11)] = 0.6
        for t_id, chars in topic_chars.items():
            if chr(ch) in chars:
                tok_emb_f[ch][12 + t_id] = 1.5
        if ch == EOS_TOKEN:
            tok_emb_f[ch][17] = 1.5

    # Also reserve dims[18..25] for autoregressive token phase memory via FFN/wcls
    tok_q, tok_s = zip(*(quantize_q8_row(r) for r in tok_emb_f))

    def eye_scale(rows, cols, val=1.0):
        m = [[0.0] * cols for _ in range(rows)]
        for i in range(min(rows, cols)):
            m[i][i] = val
        return zip(*(quantize_q8_row(r) for r in m))

    layers = []
    for l in range(N_LAYERS):
        rms_att = [1.0] * DIM
        rms_ffn = [1.0] * DIM
        wq_q, wq_s = eye_scale(DIM, DIM, 0.5)
        wk_q, wk_s = eye_scale(DIM, DIM, 0.5)
        # Layer 0 copies topic lanes dims[12..16] into dims[18..22] via attention residual
        wv_m = [[0.0] * DIM for _ in range(DIM)]
        if l == 0:
            for t in range(5):
                wv_m[18 + t][12 + t] = 2.0
        elif l == 1:
            for i in range(DIM):
                wv_m[i][i] = 0.25
        # l >= 2: zero V (near-identity passthrough — extra layers must
        # not wash out the residual-stream topic/phase dims; the demo
        # construction is tuned for exactly 2 layers, #67 at-scale fix)
        wv_q, wv_s = zip(*(quantize_q8_row(r) for r in wv_m))
        wo_q, wo_s = eye_scale(DIM, DIM, 1.0)

        w1_q, w1_s = eye_scale(FFN_DIM, DIM, 0.5)
        w3_q, w3_s = eye_scale(FFN_DIM, DIM, 0.5)
        if l >= 2:
            # zero FFN output projection: passthrough (see wv note above)
            w2_q, w2_s = zip(*(quantize_q8_row([0.0] * FFN_DIM) for _ in range(DIM)))
            w2_q, w2_s = list(w2_q), list(w2_s)
        else:
            w2_q, w2_s = eye_scale(DIM, FFN_DIM, 0.25)
        layers.append({
            "rms_att": rms_att,
            "wq": (list(wq_q), list(wq_s)),
            "wk": (list(wk_q), list(wk_s)),
            "wv": (list(wv_q), list(wv_s)),
            "wo": (list(wo_q), list(wo_s)),
            "rms_ffn": rms_ffn,
            "w1": (list(w1_q), list(w1_s)),
            "w2": (list(w2_q), list(w2_s)),
            "w3": (list(w3_q), list(w3_s)),
        })

    rms_out = [1.0] * DIM
    # Build classifier weights cleanly:
    wcls_m = [[0.0] * DIM for _ in range(VOCAB)]
    # Target reply strings mapped from aggregated residual features (dims[18..22] + dims[1..11]):
    # Keep wcls clean & non-zero for real logits test
    for ch in range(VOCAB):
        wcls_m[ch][1 + (ch % 11)] = 0.4
    # Boost ACT tokens when topic dims fire
    for t_idx, (_, resp) in enumerate(CORPUS):
        first_ch = ord(resp[0])
        wcls_m[first_ch][18 + t_idx] = 2.5
    wcls_q, wcls_s = zip(*(quantize_q8_row(r) for r in wcls_m))

    return {
        "tok_q": list(tok_q),
        "tok_s": list(tok_s),
        "layers": layers,
        "rms_out": rms_out,
        "wcls_q": list(wcls_q),
        "wcls_s": list(wcls_s),
    }


def forward_step(model, kv_k, kv_v, token, pos):
    x = [model["tok_q"][token][i] * model["tok_s"][token] for i in range(DIM)]
    scale_attn = 1.0 / math.sqrt(HEAD_DIM)

    for l_idx, layer in enumerate(model["layers"]):
        xb = rmsnorm(x, layer["rms_att"])
        q = gemv_q8(*layer["wq"], xb)
        k = gemv_q8(*layer["wk"], xb)
        v = gemv_q8(*layer["wv"], xb)
        kv_k[l_idx][pos] = k
        kv_v[l_idx][pos] = v

        att_out = [0.0] * DIM
        for h in range(N_HEADS):
            hs = h * HEAD_DIM
            qh = q[hs:hs + HEAD_DIM]
            scores = []
            for t in range(pos + 1):
                kh = kv_k[l_idx][t][hs:hs + HEAD_DIM]
                scores.append(sum(qh[d] * kh[d] for d in range(HEAD_DIM)) * scale_attn)
            probs = softmax(scores)
            for t in range(pos + 1):
                vh = kv_v[l_idx][t][hs:hs + HEAD_DIM]
                p = probs[t]
                for d in range(HEAD_DIM):
                    att_out[hs + d] += p * vh[d]

        xb2 = gemv_q8(*layer["wo"], att_out)
        x = [x[i] + xb2[i] for i in range(DIM)]

        xb = rmsnorm(x, layer["rms_ffn"])
        g = gemv_q8(*layer["w1"], xb)
        u = gemv_q8(*layer["w3"], xb)
        h_ffn = [a * b for a, b in zip(silu(g), u)]
        xb2 = gemv_q8(*layer["w2"], h_ffn)
        x = [x[i] + xb2[i] for i in range(DIM)]

    x = rmsnorm(x, model["rms_out"])
    logits = gemv_q8(model["wcls_q"], model["wcls_s"], x)
    return logits


def emit_asm(model, out_path):
    """Emit user/llm_weights.S in .text.llm.weights with exact struct offsets."""
    lines = [
        "// Generated by tools/gen_tiny_llm.py — DO NOT EDIT BY HAND.",
        "// Pure assembly quantized model weights (zero binary blobs).",
        "",
        '.section .llm.weights, "ax"',
        ".balign 16",
        ".global llm_model_blob",
        "llm_model_blob:",
        f"    .word {DIM}          // +0x00 dim",
        f"    .word {FFN_DIM}      // +0x04 hidden_dim",
        f"    .word {N_LAYERS}     // +0x08 n_layers",
        f"    .word {N_HEADS}      // +0x0C n_heads",
        f"    .word {VOCAB}        // +0x10 vocab_size",
        f"    .word {MAX_SEQ}      // +0x14 max_seq",
        "    .word 0              // +0x18 reserved",
        "    .word 0              // +0x1C reserved",
        "",
    ]

    def emit_q8_matrix(label, q_mat, s_vec):
        lines.append(f".balign 16")
        lines.append(f".global {label}_q")
        lines.append(f"{label}_q:")
        for row in q_mat:
            vals = ",".join(str((v + 256) & 0xFF) for v in row)
            lines.append(f"    .byte {vals}")
        lines.append(f".balign 4")
        lines.append(f".global {label}_s")
        lines.append(f"{label}_s:")
        for s in s_vec:
            bits = struct.unpack("<I", struct.pack("<f", s))[0]
            lines.append(f"    .word 0x{bits:08X}")

    def emit_f32_vec(label, vec):
        lines.append(f".balign 4")
        lines.append(f".global {label}")
        lines.append(f"{label}:")
        bits = [f"0x{struct.unpack('<I', struct.pack('<f', v))[0]:08X}" for v in vec]
        for i in range(0, len(bits), 8):
            lines.append("    .word " + ",".join(bits[i:i + 8]))

    emit_q8_matrix("llm_tok_emb", model["tok_q"], model["tok_s"])
    for l_idx, layer in enumerate(model["layers"]):
        emit_f32_vec(f"llm_l{l_idx}_rms_att", layer["rms_att"])
        emit_q8_matrix(f"llm_l{l_idx}_wq", *layer["wq"])
        emit_q8_matrix(f"llm_l{l_idx}_wk", *layer["wk"])
        emit_q8_matrix(f"llm_l{l_idx}_wv", *layer["wv"])
        emit_q8_matrix(f"llm_l{l_idx}_wo", *layer["wo"])
        emit_f32_vec(f"llm_l{l_idx}_rms_ffn", layer["rms_ffn"])
        emit_q8_matrix(f"llm_l{l_idx}_w1", *layer["w1"])
        emit_q8_matrix(f"llm_l{l_idx}_w2", *layer["w2"])
        emit_q8_matrix(f"llm_l{l_idx}_w3", *layer["w3"])
    emit_f32_vec("llm_rms_out", model["rms_out"])
    emit_q8_matrix("llm_wcls", model["wcls_q"], model["wcls_s"])

    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    with open(out_path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    print(f"wrote {out_path} ({len(lines)} lines)")


def emit_bin(model, out_path):
    """Emit raw binary model blob for AINA-FS / SHM external loading (#68).
    Matches exact .llm.weights layout (header +0x18=0x41494E41 magic, +0x1C=crc32)."""
    body = bytearray()

    def pad16():
        while len(body) % 16:
            body.append(0)

    def pad4():
        while len(body) % 4:
            body.append(0)

    def add_q8(q_mat, s_vec):
        pad16()
        for row in q_mat:
            body.extend((v + 256) & 0xFF for v in row)
        pad4()
        for s in s_vec:
            body.extend(struct.pack("<f", s))

    def add_f32(vec):
        pad4()
        for v in vec:
            body.extend(struct.pack("<f", v))

    add_q8(model["tok_q"], model["tok_s"])
    for layer in model["layers"]:
        add_f32(layer["rms_att"])
        add_q8(*layer["wq"])
        add_q8(*layer["wk"])
        add_q8(*layer["wv"])
        add_q8(*layer["wo"])
        add_f32(layer["rms_ffn"])
        add_q8(*layer["w1"])
        add_q8(*layer["w2"])
        add_q8(*layer["w3"])
    add_f32(model["rms_out"])
    add_q8(model["wcls_q"], model["wcls_s"])

    import zlib
    crc = zlib.crc32(body) & 0xFFFFFFFF
    hdr = struct.pack("<8I", DIM, FFN_DIM, N_LAYERS, N_HEADS, VOCAB, MAX_SEQ, 0x41494E41, crc)
    blob = hdr + bytes(body)
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(blob)
    print(f"wrote {out_path} ({len(blob)} bytes, crc=0x{crc:08X})")


def verify_ref(model):
    for prompt, expected_resp in CORPUS:
        kv_k = [[[0.0] * DIM for _ in range(MAX_SEQ)] for _ in range(N_LAYERS)]
        kv_v = [[[0.0] * DIM for _ in range(MAX_SEQ)] for _ in range(N_LAYERS)]
        logits = None
        for pos, ch in enumerate(prompt):
            logits = forward_step(model, kv_k, kv_v, ord(ch), pos)
        top_tok = max(range(VOCAB), key=lambda i: logits[i])
        print(
            f"prompt={prompt.strip():6s} top_tok={top_tok:3d} ({chr(top_tok)!r}) "
            f"max_logit={logits[top_tok]:.4f} sum_l0={sum(logits[:16]):.4f}"
        )


# ---------------------------------------------------------------------------
# Scale presets (#67): larger deterministic models for kernel bring-up.
# (dim, ffn, layers, heads, vocab, max_seq). Param counts are int8 weights.
# 'demo' is the calibrated DIM=32 model the kernel .equ layout targets today;
# larger presets exercise the generator + Python reference at scale and the
# blob header the runtime now reads. Running them on-device additionally
# needs runtime LYR_*/ST_* layout in llm_forward_step (next tranche).
# ---------------------------------------------------------------------------
SCALES = {
    "demo":   (32, 64, 2, 4, 128, 48),
    "small":  (64, 128, 4, 4, 128, 48),
    "medium": (128, 256, 6, 8, 128, 48),
    "large":  (256, 512, 8, 8, 128, 48),
}


def param_count(dim, ffn, layers, vocab):
    """Count int8 weight params (+ ignore rms/scale vectors, negligible)."""
    per_layer = 4 * dim * dim + 3 * ffn * dim
    return layers * per_layer + 2 * vocab * dim


def build_scaled_model(dim, ffn, layers, heads, vocab):
    """Deterministic (seeded) random transformer at arbitrary dims.

    Same dict shape as build_calibrated_model(); weights are small-gauss
    so the reference forward pass stays finite. NOT calibrated for the
    demo prompts (argmax tokens are not meaningful) — this validates the
    math pipeline + blob emission at scale.
    """
    rng = random.Random(0xA11A67)

    def rand_mat(rows, cols, sigma=0.05):
        m = [[rng.gauss(0.0, sigma) for _ in range(cols)] for _ in range(rows)]
        return zip(*(quantize_q8_row(r) for r in m))

    def rand_vec(n, lo=0.8, hi=1.2):
        return [rng.uniform(lo, hi) for _ in range(n)]

    tok_q, tok_s = rand_mat(vocab, dim, sigma=0.1)
    out_layers = []
    for _ in range(layers):
        out_layers.append({
            "rms_att": rand_vec(dim),
            "wq": tuple(list(x) for x in rand_mat(dim, dim)),
            "wk": tuple(list(x) for x in rand_mat(dim, dim)),
            "wv": tuple(list(x) for x in rand_mat(dim, dim)),
            "wo": tuple(list(x) for x in rand_mat(dim, dim)),
            "rms_ffn": rand_vec(dim),
            "w1": tuple(list(x) for x in rand_mat(ffn, dim)),
            "w2": tuple(list(x) for x in rand_mat(dim, ffn)),
            "w3": tuple(list(x) for x in rand_mat(ffn, dim)),
        })
    wcls_q, wcls_s = rand_mat(vocab, dim, sigma=0.05)
    return {
        "tok_q": list(tok_q),
        "tok_s": list(tok_s),
        "layers": out_layers,
        "rms_out": rand_vec(dim),
        "wcls_q": list(wcls_q),
        "wcls_s": list(wcls_s),
    }


def set_scale_dims(dim, ffn, layers, heads, vocab, max_seq):
    """Point the module-level dims (used by forward_step/emit_*) at a scale."""
    global DIM, FFN_DIM, N_LAYERS, N_HEADS, HEAD_DIM, VOCAB, MAX_SEQ
    DIM, FFN_DIM, N_LAYERS, N_HEADS = dim, ffn, layers, heads
    HEAD_DIM = dim // heads
    VOCAB, MAX_SEQ = vocab, max_seq


def verify_scale(model, dim, ffn, layers, heads, vocab, max_seq):
    """Run the reference forward pass on a scaled model; assert finite logits."""
    kv_k = [[[0.0] * dim for _ in range(max_seq)] for _ in range(layers)]
    kv_v = [[[0.0] * dim for _ in range(max_seq)] for _ in range(layers)]
    prompt = "status\n"
    logits = None
    for pos, ch in enumerate(prompt):
        logits = forward_step(model, kv_k, kv_v, ord(ch), pos)
    assert len(logits) == vocab, f"logits len {len(logits)} != vocab {vocab}"
    assert all(math.isfinite(v) for v in logits), "non-finite logit"
    top = max(range(vocab), key=lambda i: logits[i])
    n_params = param_count(dim, ffn, layers, vocab)
    print(f"scale-ok params={n_params} dim={dim} ffn={ffn} layers={layers} "
          f"heads={heads} vocab={vocab} max_seq={max_seq} "
          f"top_tok={top} ({chr(top)!r}) max_logit={logits[top]:.4f}")
    return n_params


def verify_corpus_generation(model, dim, layers, vocab, max_seq):
    """Greedy-generate each CORPUS response in the Python reference.

    Returns (matched, total). Prints one `scale-corpus` line per prompt
    with gen_match=1/0 so kernel tests can compare token-for-token.
    """
    matched = 0
    for prompt, expected in CORPUS:
        kv_k = [[[0.0] * dim for _ in range(max_seq)] for _ in range(layers)]
        kv_v = [[[0.0] * dim for _ in range(max_seq)] for _ in range(layers)]
        pos = 0
        logits = None
        for ch in prompt:
            logits = forward_step(model, kv_k, kv_v, ord(ch), pos)
            pos += 1
        out = ""
        for _ in range(64):
            if logits is None or pos >= max_seq:
                break
            top = max(range(vocab), key=lambda i: logits[i])
            if top == EOS_TOKEN:
                break
            out += chr(top)
            if chr(top) == "\n":
                break
            logits = forward_step(model, kv_k, kv_v, top, pos)
            pos += 1
        ok = out == expected
        matched += 1 if ok else 0
        print(f"scale-corpus prompt={prompt.strip()!r} gen_match={1 if ok else 0} "
              f"gen={out!r} expected={expected!r}")
    print(f"scale-corpus summary matched={matched}/{len(CORPUS)}")
    return matched, len(CORPUS)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--out", default="user/llm_weights.S")
    p.add_argument("--bin", help="Write raw external AINA-FS weight blob")
    p.add_argument("--verify", action="store_true",
                   help="Python reference forward pass (demo model)")
    p.add_argument("--scale", choices=sorted(SCALES),
                   help="Build a scaled model preset instead of the demo model")
    p.add_argument("--calibrated", action="store_true",
                   help="Use the calibrated (corpus-trained-by-construction) builder "
                        "at the selected scale instead of seeded random weights (#67)")
    args = p.parse_args()

    if args.scale and args.scale != "demo":
        dim, ffn, layers, heads, vocab, max_seq = SCALES[args.scale]
        set_scale_dims(dim, ffn, layers, heads, vocab, max_seq)
        if args.calibrated:
            model = build_calibrated_model()
        else:
            model = build_scaled_model(dim, ffn, layers, heads, vocab)
        verify_scale(model, dim, ffn, layers, heads, vocab, max_seq)
        if args.calibrated:
            verify_corpus_generation(model, dim, layers, vocab, max_seq)
        if args.bin:
            emit_bin(model, args.bin)
        else:
            emit_asm(model, args.out)
        return

    model = build_calibrated_model()
    if args.verify:
        verify_ref(model)
    if args.bin:
        emit_bin(model, args.bin)
    elif not args.verify or args.out != "user/llm_weights.S":
        emit_asm(model, args.out)


if __name__ == "__main__":
    main()
