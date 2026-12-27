# Real GGUF Model Inventory (`Stoundi` — Milestone 5)

Generated from the three target models in `Stoundi/app/models/` using
[inspect_gguf.py](../../tools/inspect_gguf.py).

## Exact Quantization Types Required

Across **all three** real models, only **five** GGML tensor types are used:

| Type | ID | Block elements | Block bytes | Used In |
|---|---:|---:|---:|---|
| `F32` | 0 | 1 | 4 | Norms, QKV biases (`gemma3`: 109, `qwen2`: 121, `llama`: 45) |
| `Q5_0` | 6 | 32 | 22 | **Most common quant type** in `gemma3` (81) and `qwen2` (133) |
| `Q8_0` | 8 | 32 | 34 | `gemma3` `token_embd` + `attn_v` (10); `qwen2` `output.weight` (13) |
| `Q4_K` | 12 | 256 | 144 | `tinyllama` (135), `gemma3` (27), `qwen2` (12) |
| `Q6_K` | 14 | 256 | 210 | `tinyllama` (21), `qwen2` (12), `gemma3` (9) |

No `BF16`, `F16`, or `IQ*` tensors appear in any of the three target models.

## Model Hyperparameters

| Field | `gemma-3-270m-it-Q4_K_M` | `qwen2.5-0.5b-instruct-q4_k_m` | `tinyllama-1.1b-chat-v1.0.Q4_K_M` |
|---|---|---|---|
| Size | **241.39 MiB** (primary) | 468.64 MiB | 637.81 MiB |
| GGUF version / tensors / KV | v3 / 236 / 45 | v3 / 291 / 26 | v3 / 201 / 23 |
| Architecture | `gemma3` | `qwen2` | `llama` |
| `block_count` | 18 | 24 | 22 |
| `embedding_length` | 640 | 896 | 2048 |
| `feed_forward_length` | 2048 | 4864 | 5632 |
| `head_count` / `head_count_kv` | 4 / 1 (GQA) | 14 / 2 (GQA) | 32 / 4 (GQA) |
| `key_length` (head dim) | 256 (explicit!) | 64 (dim/heads) | 64 (dim/heads) |
| `sliding_window` | 512 | none | none |
| `rms_epsilon` | `1e-6` | `1e-6` | `1e-5` |
| `rope.freq_base` | `1000000.0` | `1000000.0` | `10000.0` |
| Vocab size | 262,144 | 151,936 | 32,000 |
| Tokenizer model | `llama` (SentencePiece) | `gpt2` (pre: `qwen2`, byte-BPE) | `llama` (SentencePiece) |
| BOS / EOS | 2 / 106 | 151643 / 151645 | 1 / 2 |
| Embeddings | **Tied** (`token_embd.weight` `Q8_0`) | Separate (`Q5_0` / `Q8_0`) | Separate (`Q4_K` / `Q6_K`) |
| Arch extras | QK-norm, pre/post norms, GeGLU | QKV bias | Standard GQA + SwiGLU |

## Key Engineering Notes for Cortex-A53 (MT6795)

- **No `ARMv8.2-A SDOT`:** `lib/ggml_neon/` must use ARMv8.0-A NEON only behind a dispatch table so production SoCs can plug in `SDOT`/`I8MM`/`SME` later.
- **Storage layout:** `cache` (`mmcblk0p16`, 424 MiB) holds `gemma-3-270m-it-Q4_K_M.gguf` (241.39 MiB) with 182 MiB spare without touching Android `userdata`. `userdata` (`mmcblk0p17`, 56.3 GiB) holds all three.
- **RAM layout:** Confirmed primary System RAM is `0x40000000–0xEBFFFFFF` (2.6875 GiB); the dedicated 1 GiB model arena at `0x60000000–0xA0000000` fits any single model plus KV cache comfortably.
- **Gemma-3 tied embedding caveat:** `token_embd.weight` (`640 × 262144` in `Q8_0`) is ~178 MB — the bulk of the file! Optimizing `Q8_0` row matvec for the final logits step (and/or top-candidate / SMP row-split) gives the biggest tok/s win on Cortex-A53.
