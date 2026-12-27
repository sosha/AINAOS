// drivers/display/mtk_dsi_cmdq.S — MT6795 DSI0 CMDQ backend for panel_s6e3ha0.S (#370).
//
// Decoupled from hardcoded physical addresses: call mtk_dsi_cmdq_bind(base)
// before binding mtk_dsi_cmdq_send to s6e3ha0_bind_dsi().
// Register map matches docs/hardware/mt6795-dsi-init.md and fb_lk_reuse.S:
//   +0x000 DSI_START      (write 0 then 1 to kick CMDQ transfer)
//   +0x00C DSI_INTSTA     (bit 31 = engine busy)
//   +0x060 DSI_CMDQ_SIZE  (number of 32-bit cmdq words = 1)
//   +0x200 DSI_CMDQ[0]    (packed DCS packet: [param0][cmd][DI][0x00])
//     DI 0x05 = DCS short write, 0 params (param < 0)
//     DI 0x15 = DCS short write, 1 param  (param >= 0)

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ DSI_OFF_START,      0x000
.equ DSI_OFF_INTSTA,     0x00C
.equ DSI_OFF_CMDQ_SIZE,  0x060
.equ DSI_OFF_CMDQ0,      0x200
.equ DSI_DI_SHORT0,      0x0500
.equ DSI_DI_SHORT1,      0x1500
.equ DSI_WAIT_ITERS,     0x10000

.section .bss
BSS_U64 g_mtk_dsi_base

.section .text

// mtk_dsi_cmdq_bind(x0 = dsi_mmio_base)
// Sets the DSI host register base (e.g. 0x1401B000 on MT6795 or RAM stub in QEMU).
FUNC_BEGIN mtk_dsi_cmdq_bind
    ADR_ABS x9, g_mtk_dsi_base
    str x0, [x9]
    ret
FUNC_END mtk_dsi_cmdq_bind

// mtk_dsi_pack_dcs(w0 = dcs_cmd, w1 = param_or_neg1) -> w0 = DSI_CMDQ[0] word
// Pure helper matching stock gn_smd_s6e3ha0_wqhd cmdq encoding (docs/hardware/s6e3ha0-init.md).
FUNC_BEGIN mtk_dsi_pack_dcs
    and w2, w0, #0xFF
    lsl w2, w2, #16
    tbnz w1, #31, 1f                 // param < 0 => 0-param short write (DI 0x05)
    and w3, w1, #0xFF
    lsl w3, w3, #24
    orr w0, w2, w3
    mov w4, #DSI_DI_SHORT1
    orr w0, w0, w4
    ret
1:
    mov w4, #DSI_DI_SHORT0
    orr w0, w2, w4
    ret
FUNC_END mtk_dsi_pack_dcs

// mtk_dsi_cmdq_send(w0 = dcs_cmd, w1 = param_or_neg1) -> w0 = E_OK / ENODEV / EIO
// Matches s6e3ha0_bind_dsi callback signature.
FUNC_BEGIN mtk_dsi_cmdq_send
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    ADR_ABS x9, g_mtk_dsi_base
    ldr x19, [x9]
    cbz x19, 9f                      // unbound => ENODEV

    bl mtk_dsi_pack_dcs
    mov w20, w0

    // Wait for engine not busy (bit 31 of DSI_INTSTA == 0).
    mov w10, #DSI_WAIT_ITERS
1:
    ldr w11, [x19, #DSI_OFF_INTSTA]
    tbz w11, #31, 2f
    subs w10, w10, #1
    b.ne 1b
    mov w0, #EIO
    b 8f

2:
    str w20, [x19, #DSI_OFF_CMDQ0]
    mov w11, #1
    str w11, [x19, #DSI_OFF_CMDQ_SIZE]
    str wzr, [x19, #DSI_OFF_START]
    mov w11, #1
    str w11, [x19, #DSI_OFF_START]
    dsb sy
    mov w0, #E_OK
8:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
9:
    mov w0, #ENODEV
    b 8b
FUNC_END mtk_dsi_cmdq_send
