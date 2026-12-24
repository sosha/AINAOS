// hal/usb_mu3d.S — MT6795 SSUSB/MU3D device-controller primitives.
//
// Register offsets and bit definitions follow the vendor MTK 3.18 MU3D
// headers (ssusb_hw_regs.h, ssusb_sifslv_ippc_c_header.h). This is a
// separate controller from hal/usb_phy.S's standalone USB0 MUSB block.
//
// The routines below implement only the digital IP/device reset sequence.
// They require the board power stage to have enabled top_usb30, peri-usb0,
// the reference oscillator, VUSB33/VUSB10, and recovered/calibrated U2 PHY.
// AINAOS does not yet provide that stage, so these routines are NOT called
// at boot and do not claim to enable the PHY or enumerate USB.

.equ MU3D_MAC_BASE,       0x11270000
.equ MU3D_SIF_BASE,       0x11280000
.equ MU3D_IPPC_BASE,      0x00000700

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

