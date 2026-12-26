// hal/usb_mu3d.S — MT6795 SSUSB/MU3D device-controller primitives.
//
// Register offsets and bit definitions follow the vendor MTK 3.18 MU3D
// headers (ssusb_hw_regs.h, ssusb_sifslv_ippc_c_header.h). This is a
// separate controller from hal/usb_phy.S's standalone USB0 MUSB block.
//
// Board-level clock, PMIC, and U2 PHY setup is also provided below. The
// combined bring-up remains explicit and is not wired to the normal boot path
// until the U3D EP0/endpoint backend is ready.

.equ MU3D_MAC_BASE,       0x11271000
.equ MU3D_SIF_BASE,       0x11280000
.equ MU3D_IPPC_BASE,      0x00000700
.equ MU3D_PHYA_BASE,      0x11290B00
.equ MU3D_U2PHY_BASE,     0x11280800
.equ MU3D_USBPHYACR4,     0x11290810
.equ MU3D_USBPHYACR5,     0x11290814
.equ MU3D_USBPHYACR6,     0x11290818
.equ MU3D_DTM0,           0x68
.equ MU3D_DTM1,           0x6C
.equ MU3D_ACR4,           0x20
.equ MU3D_ACR5,           0x24
.equ MU3D_ACR6,           0x28
.equ MU3D_FMCR0,          0x100
.equ MU3D_FM_OUT,         0x10C
.equ MU3D_FRCK,           0x110

.equ MU3D_PMIC_6332_VUSB33, 0x8CBA
.equ MU3D_PMIC_6332_STATUS0, 0x8024
.equ MU3D_PMIC_6331_VUSB10, 0x0530
.equ MU3D_PMIC_6331_ENABLE, 0x0520
.equ MU3D_PMIC_6331_STATUS1, 0x0112

// Vendor ssusb_sifslv_ippc_c_header.h offsets from SIF base.
.equ MU3D_IP_PW_CTRL0,    0x00
.equ MU3D_IP_PW_CTRL2,    0x08
.equ MU3D_IP_PW_STS1,     0x10
.equ MU3D_U2_CTRL_0P,     0x50
.equ MU3D_REF_CK_CTRL,    0x8C
.equ MU3D_DEV_RST_CTRL,   0x98

// Vendor ssusb_dev_c_header.h offsets from MAC base.
.equ MU3D_LV1ISR,         0x00
.equ MU3D_LV1IER,         0x04
.equ MU3D_EPISR,          0x80
.equ MU3D_EPIER,          0x84
.equ MU3D_EP0CSR,         0x100

.equ MU3D_IP_SW_RST,      0x00000001
.equ MU3D_IP_DEV_PDN,     0x00000001
.equ MU3D_U2_PORT_MODE_MASK, 0x00000007 // DIS | PDN | HOST_SEL
.equ MU3D_DEV_SW_RST,     0x00000001
.equ MU3D_DEV_READY_MASK, 0x0000000E // DEV/QMU/BMU reset deasserted
.equ MU3D_REF_CLOCKS,     0x0000000F // vendor enables all four ref gates

// MT6795 project PHY field locations (mtk-phy-asic.h, E60802).
.equ PHY_ISO_EN,           0x80000000
.equ PHY_BC11_EN,          0x00800000
.equ PHY_DP_100K_MODE,     0x00040000
.equ PHY_OTG_VBUSCMP_EN,   0x00100000
.equ PHY_SQTH_MASK,        0x0000000F
.equ PHY_SQTH_6,           0x00000006
.equ PHY_HS_100U_U3_EN,    0x00000800
.equ PHY_FORCE_UART_EN,    0x04000000
.equ PHY_UART_EN,          0x00010000
.equ PHY_FORCE_SUSPENDM,   0x00040000
.equ PHY_FORCE_DP_PULL,    0x00100000
.equ PHY_FORCE_DM_PULL,    0x00200000
.equ PHY_FORCE_XCVRSEL,    0x00080000
.equ PHY_FORCE_TERMSEL,    0x00020000
.equ PHY_FORCE_DATAIN,     0x00800000
.equ PHY_DTM1_CLEAR_MASK,  0x00010000
.equ PHY_VUSB10_ON,        0x00000020
.equ PHY_SRCAL_EN,         0x00008000
.equ PHY_SRCTRL_MASK,      0x00007000

// usb_mu3d_board_power_clock_init() -> x0=0 or -1 (PWRAP timeout).
// PMIC order follows MT6795 mtk-phy-asic.c: VUSB33 then VUSB10 at 1.0V,
// followed by top/peripheral clocks. PMIC EN_STATUS fields are polled.
.global usb_mu3d_board_power_clock_init
.type usb_mu3d_board_power_clock_init, %function
#ifdef PLATFORM_MT6795
usb_mu3d_board_power_clock_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    // MT6332 VUSB33 enable bit 10.
    mov x0, #MU3D_PMIC_6332_VUSB33
    bl pwrap_read16
    cmn x0, #1
    b.eq 9f
    orr x1, x0, #0x400
    mov x0, #MU3D_PMIC_6332_VUSB33
    bl pwrap_write16
    cmn x0, #1
    b.eq 9f
    mov x19, #0x4000
1:
    mov x0, #MU3D_PMIC_6332_STATUS0
    bl pwrap_read16
    cmn x0, #1
    b.eq 9f
    tst x0, #4
    b.ne 2f
    subs x19, x19, #1
    b.ne 1b
    b 9f
2:
    // MT6331 VUSB10 selector 0 is 1.0 V; program before enable bit 10.
    mov x0, #MU3D_PMIC_6331_VUSB10
    bl pwrap_read16
    cmn x0, #1
    b.eq 9f
    bic x1, x0, #0x78
    mov x0, #MU3D_PMIC_6331_VUSB10
    bl pwrap_write16
    cmn x0, #1
    b.eq 9f
    mov x0, #MU3D_PMIC_6331_ENABLE
    bl pwrap_read16
    cmn x0, #1
    b.eq 9f
    orr x1, x0, #0x400
    mov x0, #MU3D_PMIC_6331_ENABLE
    bl pwrap_write16
    cmn x0, #1
    b.eq 9f
    mov x19, #0x4000
3:
    mov x0, #MU3D_PMIC_6331_STATUS1
    bl pwrap_read16
    cmn x0, #1
    b.eq 9f
    tst x0, #0x1000
    b.ne 4f
    subs x19, x19, #1
    b.ne 3b
    b 9f
4:
    // AP_PLL_CON2 (0x10209008): AD_SSUSB_XTAL_CK enables bits 0..2.
    movz x20, #0x9008
    movk x20, #0x1020, lsl #16
    ldr w0, [x20]
    orr w0, w0, #1
    str w0, [x20]
    dsb sy
    mov x19, #0x6000       // vendor udelay(100) between crystal stages
5:  subs x19, x19, #1
    b.ne 5b
    ldr w0, [x20]
    orr w0, w0, #6
    str w0, [x20]
    dsb sy

    // CLK_CFG_3 MUX_USB30 gate is bit 7 (keep vendor-selected source).
    movz x20, #0x0070
    movk x20, #0x1000, lsl #16
    ldr w0, [x20]
    bic w0, w0, #0x80
    str w0, [x20]
    dsb sy
    // PERI_PDN0_CLR bit 10 enables MT_CG_PERI_USB0.
    movz x20, #0x3010
    movk x20, #0x1000, lsl #16
    mov w0, #0x400
    str w0, [x20]
    dsb sy
    mov x19, #0x1800
6:  subs x19, x19, #1
    b.ne 6b
    mov x0, #0
    b 10f
9:
    mov x0, #-1
10:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#else
usb_mu3d_board_power_clock_init:
    mov x0, #-1
    ret
#endif

// usb_mu3d_u2_recover_calibrate() -> x0=0 if FM calibration succeeded,
// x0=1 when vendor fallback SRCTRL=4 is used. Uses MT6795 U2 SIF/PHY map.
.global usb_mu3d_u2_recover_calibrate
.type usb_mu3d_u2_recover_calibrate, %function
usb_mu3d_u2_recover_calibrate:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    // Vendor allows 50us for VUSB rails and clocks to settle.
    mov x9, #0x3000
16: subs x9, x9, #1
    b.ne 16b
    // Enable internal VUSB10 PHY switch after the PMIC rail is ready.
    movz x20, #0x0B00
    movk x20, #0x1129, lsl #16
    ldr w0, [x20]
    orr w0, w0, #PHY_VUSB10_ON
    str w0, [x20]

    // USBPHYACR6: release isolation, disable BC1.1, configure OTG comparator.
    movz x20, #0x0818
    movk x20, #0x1129, lsl #16
    ldr w0, [x20]
    bic w0, w0, #PHY_ISO_EN
    bic w0, w0, #PHY_BC11_EN
    bic w0, w0, #PHY_SQTH_MASK
    orr w0, w0, #PHY_OTG_VBUSCMP_EN
    orr w0, w0, #PHY_SQTH_6
    str w0, [x20]

    // USBPHYACR5: enable the vendor U3 HS 100uA path; keep SRCTRL for calibration.
    movz x20, #0x0814
    movk x20, #0x1129, lsl #16
    ldr w0, [x20]
    orr w0, w0, #PHY_HS_100U_U3_EN
    str w0, [x20]

    // DTM0/DTM1 and ACR4: USB mode, UART off, release forced line state.
    movz x20, #0x0868
    movk x20, #0x1128, lsl #16
    ldr w0, [x20]
    bic w0, w0, #PHY_FORCE_UART_EN
    bic w0, w0, #PHY_FORCE_SUSPENDM
    bic w0, w0, #PHY_FORCE_DP_PULL
    bic w0, w0, #PHY_FORCE_DM_PULL
    bic w0, w0, #PHY_FORCE_XCVRSEL
    bic w0, w0, #PHY_FORCE_TERMSEL
    bic w0, w0, #PHY_FORCE_DATAIN
    bic w0, w0, #0xC0000000
    mov w9, #0xF4
    bic w0, w0, w9
    str w0, [x20]
    add x20, x20, #4
    ldr w0, [x20]
    bic w0, w0, #PHY_UART_EN
    bic w0, w0, #PHY_DTM1_CLEAR_MASK
    str w0, [x20]
    // U2PHYACR4 GPIO and DP/DM 100K controls live in the U2 SIF window.
    movz x20, #0x0820
    movk x20, #0x1128, lsl #16
    ldr w0, [x20]
    mov w9, #0x300         // GPIO_CTL/MODE
    movk w9, #3, lsl #16   // DP/DM 100K enables (bits 16/17)
    bic w0, w0, w9
    orr w0, w0, #PHY_DP_100K_MODE
    str w0, [x20]

    // Vendor usb_phy_recover waits 800us before forcing valid session state.
    movz x9, #0xB000
    movk x9, #4, lsl #16
15: subs x9, x9, #1
    b.ne 15b
    movz x20, #0x086C
    movk x20, #0x1128, lsl #16
    ldr w1, [x20]
    mov w9, #0x3400           // FORCE_VBUSVALID | FORCE_AVALID | FORCE_SESSEND
    orr w1, w1, w9
    mov w9, #0x24             // RG_VBUSVALID | RG_AVALID; RG_SESSEND=0
    orr w1, w1, w9
    bic w1, w1, #0x10
    str w1, [x20]

    // Set HSTX source calibration and run the vendor FM counter.
    movz x20, #0x0814
    movk x20, #0x1129, lsl #16
    ldr w0, [x20]
    orr w0, w0, #PHY_SRCAL_EN
    str w0, [x20]
    movz x20, #0x0110
    movk x20, #0x1128, lsl #16
    ldr w0, [x20]
    orr w0, w0, #0x100
    str w0, [x20]
    movz x20, #0x0100
    movk x20, #0x1128, lsl #16
    ldr w0, [x20]
    bic w0, w0, #0x00FFFFFF
    orr w0, w0, #0x400
    str w0, [x20]
    ldr w0, [x20]
    orr w0, w0, #0x01000000
    str w0, [x20]
    mov x19, #0x6000
7:  subs x19, x19, #1
    b.ne 7b
    mov x19, #10
8:
    movz x20, #0x010C
    movk x20, #0x1128, lsl #16
    ldr w0, [x20]
    cbnz w0, 11f
    mov x9, #0x6000
12: subs x9, x9, #1
    b.ne 12b
    subs x19, x19, #1
    b.ne 8b
11:
    // Stop FM and free-run clocks before applying SRCTRL.
    movz x20, #0x0100
    movk x20, #0x1128, lsl #16
    ldr w1, [x20]
    bic w1, w1, #0x01000000
    str w1, [x20]
    movz x20, #0x0110
    movk x20, #0x1128, lsl #16
    ldr w1, [x20]
    bic w1, w1, #0x100
    str w1, [x20]
    movz x20, #0x0814
    movk x20, #0x1129, lsl #16
    ldr w1, [x20]
    bic w1, w1, #PHY_SRCAL_EN
    cbz w0, 13f
    // REF_CK=26 MHz, U2 coefficient=28. SRCTRL=floor(745472/FM_OUT).
    movz x9, #0x6000
    movk x9, #0x000B, lsl #16
    udiv x9, x9, x0
    and x9, x9, #7
    bic w1, w1, #PHY_SRCTRL_MASK
    lsl x9, x9, #12
    orr w1, w1, w9
    str w1, [x20]
    mov x0, #0
    b 14f
13:
    bic w1, w1, #PHY_SRCTRL_MASK
    orr w1, w1, #0x4000
    str w1, [x20]
    mov x0, #1
14:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// Full vendor order: rails/clocks, U2 recovery/calibration, then IP reset.
.global usb_mu3d_vendor_init
.type usb_mu3d_vendor_init, %function
usb_mu3d_vendor_init:
    stp x29, x30, [sp, #-16]!
    bl usb_mu3d_board_power_clock_init
    cbnz x0, 1f
    bl usb_mu3d_u2_recover_calibrate
    bl usb_mu3d_digital_init
1:  ldp x29, x30, [sp], #16
    ret

// usb_mu3d_mac_read32(x0 = offset) -> w0 = MAC register value.
.global usb_mu3d_mac_read32
.type usb_mu3d_mac_read32, %function
usb_mu3d_mac_read32:
    movz x9, #(MU3D_MAC_BASE & 0xFFFF)
    movk x9, #((MU3D_MAC_BASE >> 16) & 0xFFFF), lsl #16
    ldr w0, [x9, x0]
    dsb sy
    ret

// usb_mu3d_sif_read32(x0 = offset) -> w0 = SIF/IPPC register value.
.global usb_mu3d_sif_read32
.type usb_mu3d_sif_read32, %function
usb_mu3d_sif_read32:
    movz x9, #(MU3D_SIF_BASE & 0xFFFF)
    movk x9, #((MU3D_SIF_BASE >> 16) & 0xFFFF), lsl #16
    ldr w0, [x9, x0]
    dsb sy
    ret

// usb_mu3d_sif_write32(x0 = offset, w1 = value).
.global usb_mu3d_sif_write32
.type usb_mu3d_sif_write32, %function
usb_mu3d_sif_write32:
    movz x9, #(MU3D_SIF_BASE & 0xFFFF)
    movk x9, #((MU3D_SIF_BASE >> 16) & 0xFFFF), lsl #16
    str w1, [x9, x0]
    dsb sy
    ret

// usb_mu3d_mac_write32(x0 = offset, w1 = value).
.global usb_mu3d_mac_write32
.type usb_mu3d_mac_write32, %function
usb_mu3d_mac_write32:
    movz x9, #(MU3D_MAC_BASE & 0xFFFF)
    movk x9, #((MU3D_MAC_BASE >> 16) & 0xFFFF), lsl #16
    str w1, [x9, x0]
    dsb sy
    ret

// usb_mu3d_digital_init() -> x0 = 0 if reset released, -1 on timeout.
// Caller must first perform the board-specific clocks/regulators/PHY stage.
// This follows mu3d_hal_ssusb_en(), ssusb_mac_sw_reset(), and
// mu3d_hal_rst_dev() in the vendor musb_init.c/mu3d_hal_usb_drv.c.
.global usb_mu3d_digital_init
.type usb_mu3d_digital_init, %function
usb_mu3d_digital_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    // Deassert SSUSB IP reset, clear device power-down, select U2 device
    // mode, and open reference clock gates as in mu3d_hal_ssusb_en().
    mov x0, #(MU3D_IPPC_BASE + MU3D_IP_PW_CTRL0)
    bl usb_mu3d_sif_read32
    bic w0, w0, #MU3D_IP_SW_RST
    mov w1, w0
    mov x0, #(MU3D_IPPC_BASE + MU3D_IP_PW_CTRL0)
    bl usb_mu3d_sif_write32

    mov x0, #(MU3D_IPPC_BASE + MU3D_IP_PW_CTRL2)
    bl usb_mu3d_sif_read32
    bic w0, w0, #MU3D_IP_DEV_PDN
    mov w1, w0
    mov x0, #(MU3D_IPPC_BASE + MU3D_IP_PW_CTRL2)
    bl usb_mu3d_sif_write32

    mov x0, #(MU3D_IPPC_BASE + MU3D_U2_CTRL_0P)
    bl usb_mu3d_sif_read32
    bic w0, w0, #MU3D_U2_PORT_MODE_MASK
    mov w1, w0
    mov x0, #(MU3D_IPPC_BASE + MU3D_U2_CTRL_0P)
    bl usb_mu3d_sif_write32

    mov x0, #(MU3D_IPPC_BASE + MU3D_REF_CK_CTRL)
    bl usb_mu3d_sif_read32
    orr w0, w0, #MU3D_REF_CLOCKS
    mov w1, w0
    mov x0, #(MU3D_IPPC_BASE + MU3D_REF_CK_CTRL)
    bl usb_mu3d_sif_write32

    // Reset the whole SSUSB IP, then release it.
    mov x0, #(MU3D_IPPC_BASE + MU3D_IP_PW_CTRL0)
    bl usb_mu3d_sif_read32
    orr w0, w0, #MU3D_IP_SW_RST
    mov w1, w0
    mov x0, #(MU3D_IPPC_BASE + MU3D_IP_PW_CTRL0)
    bl usb_mu3d_sif_write32
    mov x0, #(MU3D_IPPC_BASE + MU3D_IP_PW_CTRL0)
    bl usb_mu3d_sif_read32
    bic w0, w0, #MU3D_IP_SW_RST
    mov w1, w0
    mov x0, #(MU3D_IPPC_BASE + MU3D_IP_PW_CTRL0)
    bl usb_mu3d_sif_write32

    // Reset all device submodules and wait until DEV, BMU, and QMU reset
    // status bits report deasserted. Keep the wait finite for a dead clock.
    mov x0, #(MU3D_IPPC_BASE + MU3D_DEV_RST_CTRL)
    mov w1, #MU3D_DEV_SW_RST
    bl usb_mu3d_sif_write32
    mov x0, #(MU3D_IPPC_BASE + MU3D_DEV_RST_CTRL)
    mov w1, wzr
    bl usb_mu3d_sif_write32

    mov x19, #0x10000
    mov x20, #(MU3D_IPPC_BASE + MU3D_IP_PW_STS1)
1:
    mov x0, x20
    bl usb_mu3d_sif_read32
    and w1, w0, #MU3D_DEV_READY_MASK
    cmp w1, #MU3D_DEV_READY_MASK
    b.eq 2f
    subs x19, x19, #1
    b.ne 1b
    mov x0, #-1
    b 3f
2:
    mov x0, #0
3:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

