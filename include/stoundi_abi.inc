// include/stoundi_abi.inc — Versioned SHM/mailbox ABI for Stoundi EL0 daemon.
// Single source of truth: every offset carries an explicit width suffix to
// prevent 64-bit loads from straddling adjacent 32-bit fields.
// Physical base comes solely from platform/<board>/memmap.inc (BOARD_SHM_PA).

.ifndef AINAOS_STOUNDI_ABI_INC
.equ AINAOS_STOUNDI_ABI_INC, 1

.equ STOUNDI_MAGIC_VAL,        0x41494E41  // "AINA"
.equ STOUNDI_ABI_VERSION,      2

.equ STOUNDI_STATUS_INIT,      0
.equ STOUNDI_STATUS_READY,     1
.equ STOUNDI_STATUS_BUSY,      2
.equ STOUNDI_STATUS_ERROR,     3

.equ STOUNDI_MODEL_SRC_EMB,    0           // tiny embedded fallback GGUF in boot image
.equ STOUNDI_MODEL_SRC_STORE,  1           // real .gguf loaded from eMMC/AINA-FS
.equ STOUNDI_MODEL_SRC_SHM,    2           // external buffer mapped in SHM

// SHM header offsets (base = SHM VA 0x4030000000 or BOARD_SHM_PA on kernel side).
.equ ST_OFF_MAGIC_U32,         0x000
.equ ST_OFF_STATUS_U32,        0x004
.equ ST_OFF_TOKS_U32,          0x008       // tokens/sec * 1 (integer)
.equ ST_OFF_LAST_TOK_U32,      0x00C
.equ ST_OFF_LOGIT_M_I32,       0x010       // max logit * 1000
.equ ST_OFF_REQ_SEQ_U32,       0x014
.equ ST_OFF_ACK_SEQ_U32,       0x018
.equ ST_OFF_REQ_CNT_U32,       0x01C
.equ ST_OFF_PROMPT_BUF,        0x020       // char[64], NUL-terminated UTF-8
.equ ST_PROMPT_CAP,            64
.equ ST_OFF_REPLY_BUF,         0x060       // char[96], NUL-terminated UTF-8
.equ ST_REPLY_CAP,             96
.equ ST_OFF_ACT_BUF,           0x0C0       // char[32], optional action token
.equ ST_ACT_CAP,               32
.equ ST_OFF_TEMP_M_U32,        0x0E0       // temperature * 1000 (0 = greedy)
.equ ST_OFF_TOPK_U32,          0x0E4
.equ ST_OFF_RNG_U32,           0x0E8
.equ ST_OFF_MODEL_SRC_U32,     0x0EC       // STOUNDI_MODEL_SRC_*
.equ ST_OFF_BENCH_U32,         0x0F0       // one-shot continuation count for bench
.equ ST_OFF_GEN_LEN_U32,       0x0F4
.equ ST_OFF_KV_BYTES_U32,      0x0F8
.equ ST_OFF_ABI_VER_U32,       0x0FC       // STOUNDI_ABI_VERSION
.equ ST_OFF_GEN_BUF,           0x100       // char[64] continuation bytes
.equ ST_GEN_CAP,               64
.equ ST_OFF_MODEL_NAME_BUF,    0x140       // char[64] active model name
.equ ST_MODEL_NAME_CAP,        64
.equ ST_OFF_MODEL_BYTES_U64,   0x180       // active model size in bytes
.equ ST_OFF_ERR_CODE_I32,      0x188       // last negative errno (0 = OK)
.equ ST_OFF_EXT_MODEL_OFF,     0x100000    // +1 MiB external model staging offset

.endif
