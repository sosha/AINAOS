// gui/widgets/status_bar_model.S — Pure snapshot struct for āinaUI status bar.
// Host runtime populates this snapshot so gui/widgets/ never calls hal/ directly.

.include "include/asm_macros.inc"

.equ SB_OFF_CLOCK_SOD_U32,    0x00   // seconds of day (0..86399)
.equ SB_OFF_BAT_MV_U32,       0x04   // millivolts
.equ SB_OFF_BAT_PCT_U32,      0x08   // 0..100
.equ SB_OFF_STOUNDI_ST_U32,   0x0C   // STOUNDI_STATUS_*
.equ SB_OFF_DIAG_MODE_U32,    0x10   // 0=demo, 1=diag
.equ SB_OFF_RESERVED_U32,     0x14
.equ SB_OFF_STAMP_PTR_U64,    0x18   // active build stamp string ptr
.equ SB_SIZE,                 0x20

.section .bss
.balign 8
g_status_snapshot:
    .zero SB_SIZE

.section .text

// ainaui_status_update(w0 = clock_sod, w1 = bat_mv, w2 = bat_pct,
//                      w3 = stoundi_st, w4 = diag_mode, x5 = stamp_ptr)
FUNC_BEGIN ainaui_status_update
    ADR_ABS x9, g_status_snapshot
    str w0, [x9, #SB_OFF_CLOCK_SOD_U32]
    str w1, [x9, #SB_OFF_BAT_MV_U32]
    str w2, [x9, #SB_OFF_BAT_PCT_U32]
    str w3, [x9, #SB_OFF_STOUNDI_ST_U32]
    str w4, [x9, #SB_OFF_DIAG_MODE_U32]
    str x5, [x9, #SB_OFF_STAMP_PTR_U64]
    ret
FUNC_END ainaui_status_update

// ainaui_status_get() -> x0 = const struct status_snapshot *
FUNC_BEGIN ainaui_status_get
    ADR_ABS x0, g_status_snapshot
    ret
FUNC_END ainaui_status_get
