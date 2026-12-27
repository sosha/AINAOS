// include/gguf_abi.inc — GGUF v3 format constants & GGML quant type IDs.
// Derived from real target models (see docs/llm/gguf-spec-notes.md).

.ifndef AINAOS_GGUF_ABI_INC
.equ AINAOS_GGUF_ABI_INC, 1

.equ GGUF_MAGIC,              0x46554747  // "GGUF" little-endian
.equ GGUF_VERSION_3,          3
.equ GGUF_DEFAULT_ALIGNMENT,  32

// GGUF v3 header (24 bytes)
.equ GGUF_HDR_MAGIC_U32,      0x00
.equ GGUF_HDR_VER_U32,        0x04
.equ GGUF_HDR_NTENSORS_U64,   0x08
.equ GGUF_HDR_NKV_U64,        0x10
.equ GGUF_HDR_SIZE,           24

// GGUF metadata value types
.equ GGUF_TYPE_UINT8,         0
.equ GGUF_TYPE_INT8,          1
.equ GGUF_TYPE_UINT16,        2
.equ GGUF_TYPE_INT16,         3
.equ GGUF_TYPE_UINT32,        4
.equ GGUF_TYPE_INT32,         5
.equ GGUF_TYPE_FLOAT32,       6
.equ GGUF_TYPE_BOOL,          7
.equ GGUF_TYPE_STRING,        8
.equ GGUF_TYPE_ARRAY,         9
.equ GGUF_TYPE_UINT64,        10
.equ GGUF_TYPE_INT64,         11
.equ GGUF_TYPE_FLOAT64,       12

// Exact GGML tensor types used by Gemma-3 270M, Qwen2.5 0.5B, TinyLlama 1.1B
.equ GGML_TYPE_F32,           0
.equ GGML_TYPE_Q5_0,          6
.equ GGML_TYPE_Q8_0,          8
.equ GGML_TYPE_Q4_K,          12
.equ GGML_TYPE_Q6_K,          14

// Block geometry (elements per block / bytes per block)
.equ GGML_Q5_0_QK,            32
.equ GGML_Q5_0_BYTES,         22          // f16 d (2) + qh (4) + qs (16)
.equ GGML_Q8_0_QK,            32
.equ GGML_Q8_0_BYTES,         34          // f16 d (2) + qs (32)
.equ GGML_Q4_K_QK,            256
.equ GGML_Q4_K_BYTES,         144         // f16 d (2) + f16 dmin (2) + scales (12) + qs (128)
.equ GGML_Q6_K_QK,            256
.equ GGML_Q6_K_BYTES,         210         // ql (128) + qh (64) + scales (16) + f16 d (2)

// Parsed tensor descriptor entry (64 bytes, naturally aligned)
.equ GGT_OFF_NAME_PTR_U64,    0x00
.equ GGT_OFF_DATA_PTR_U64,    0x08
.equ GGT_OFF_DATA_OFF_U64,    0x10
.equ GGT_OFF_NE0_U64,         0x18
.equ GGT_OFF_NE1_U64,         0x20
.equ GGT_OFF_TYPE_U32,        0x28
.equ GGT_OFF_NDIMS_U32,       0x2C
.equ GGT_OFF_BYTE_SIZE_U64,   0x30
.equ GGT_OFF_RESERVED_U64,    0x38
.equ GGT_SIZE,                64

.endif
