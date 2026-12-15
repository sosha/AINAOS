// hal/usb_phy.S — USB0 PERICFG clock/reset unlock + PHY power-on
// (#58 Phase 3).
//
// Sequences are verbatim from the MTK BSP (lineage kernel extracts):
//   - PERI clock ungate: MT_CG_PERI_USB0 is bit 10 of the PERI PDN0
//     group; ungate = write (1<<10) to PERI_PDN0_CLR (PERICFG+0x10),
//     mt_clkmgr.h PERI_PDN0_CLR + PERI USB0 enum = 10.
//   - IP reset pulse: RMW bit29 of PERICFG+0x00, hold 10 ms, clear
//     (usb20_otg_if.c musb_otg_reset_usb).
//   - PHY power-on (usb20_phy.c usb_phy_poweron): clock on, 50 us,
//     force-UART off, BC11 SW off, DP/DM 100K pulls off, OTG enable,
//     release force-suspend, 800 us, force device mode. PHY byte
//     registers live at 0x11210800 + offset (USB_SIF 0x11210000 +
//     0x800 window, per DTS USB0 reg1 + USBPHY_*8 macros).
//   - Post-reset: USB_L1INTM (USB0+0xA4) = 0x105, INTRTXE = 1,
//     INTRUSBE = 0xF7 (musb_otg_reset_usb tail).
//
// The kernel also enables INFRACFG clocks MT_CG_INFRA_USB(_MCU) in
// usb_enable_clock(); those enum bits are not present in the
// extracted headers (mt_clkmgr.h has no INFRA_USB entry), so they
// are NOT programmed here — recorded as a remaining gap in
// docs/hardware/usb-phase3-blocker.md. HS slew-rate calibration and
// BC1.2 detect are likewise out of scope for this slice.
//
// USB_EP0_TEST swaps PERICFG/PHY/L1INTM for fake cells so the
// sequences are validated on QEMU (`usbtest` phy-* cases).

.equ PERICFG_BASE, 0x10003000
.equ USB0_BASE,    0x11200000
.equ PHY_BASE,     0x11210800
.equ PERI_PDN0_CLR, 0x10
.equ REG_L1INTM,   0xA4

.section .bss
.balign 8
#ifdef USB_EP0_TEST
g_fake_pericfg:  .skip 32               // 8 words at PERICFG+0x00..
g_fake_phy:      .skip 256              // PHY byte window
g_fake_l1intm:   .skip 8
#endif

.section .text
.align 4

// usb_peri_rd32(x0 = off) -> x0 = word at PERICFG+off. Leaf.
.type usb_peri_rd32, @function
usb_peri_rd32:
#ifdef USB_EP0_TEST
    adrp x9, g_fake_pericfg
    add x9, x9, :lo12:g_fake_pericfg
    ldr w0, [x9, x0]
    ret
#else
    movz x9, #PERICFG_BASE & 0xFFFF
    movk x9, #(PERICFG_BASE >> 16) & 0xFFFF, lsl #16
    ldr w0, [x9, x0]
    ret
#endif

// usb_peri_wr32(x0 = off, x1 = val). Leaf.
.type usb_peri_wr32, @function
usb_peri_wr32:
#ifdef USB_EP0_TEST
    adrp x9, g_fake_pericfg
    add x9, x9, :lo12:g_fake_pericfg
    str w1, [x9, x0]
    ret
#else
    movz x9, #PERICFG_BASE & 0xFFFF
    movk x9, #(PERICFG_BASE >> 16) & 0xFFFF, lsl #16
    str w1, [x9, x0]
    ret
#endif

// uphy_rd8(x0 = off) -> x0 = byte at PHY+off. Leaf.
.type uphy_rd8, @function
uphy_rd8:
#ifdef USB_EP0_TEST
    adrp x9, g_fake_phy
    add x9, x9, :lo12:g_fake_phy
    ldrb w0, [x9, x0]
    ret
#else
    movz x9, #PHY_BASE & 0xFFFF
    movk x9, #(PHY_BASE >> 16) & 0xFFFF, lsl #16
    ldrb w0, [x9, x0]
    ret
#endif

// uphy_wr8(x0 = off, x1 = val). Leaf.
.type uphy_wr8, @function
uphy_wr8:
#ifdef USB_EP0_TEST
    adrp x9, g_fake_phy
    add x9, x9, :lo12:g_fake_phy
    strb w1, [x9, x0]
    ret
#else
    movz x9, #PHY_BASE & 0xFFFF
    movk x9, #(PHY_BASE >> 16) & 0xFFFF, lsl #16
    strb w1, [x9, x0]
    ret
#endif

// uphy_clr8(x0 = off, x1 = mask) — PHY[off] &= ~mask. Leaf-ish.
.type uphy_clr8, @function
uphy_clr8:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    bl uphy_rd8
    bic x0, x0, x20
    mov x1, x0
    mov x0, x19
    bl uphy_wr8
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// uphy_set8(x0 = off, x1 = mask) — PHY[off] |= mask. Leaf-ish.
.type uphy_set8, @function
uphy_set8:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    bl uphy_rd8
    orr x0, x0, x20
    mov x1, x0
    mov x0, x19
    bl uphy_wr8
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_musb_wr32(x0 = off, x1 = val) — 32-bit USB0+off write (L1INTM).
.type usb_musb_wr32, @function
usb_musb_wr32:
#ifdef USB_EP0_TEST
    cmp x0, #REG_L1INTM
    b.ne 1f
    adrp x9, g_fake_l1intm
    add x9, x9, :lo12:g_fake_l1intm
    str x1, [x9]
1:
    ret
#else
    movz x9, #USB0_BASE & 0xFFFF
    movk x9, #(USB0_BASE >> 16) & 0xFFFF, lsl #16
    str w1, [x9, x0]
    ret
#endif

// usb_clock_on() — ungate the PERI USB0 clock (write bit10 to
// PERI_PDN0_CLR; write-1 clears the PDN bit so STA reads ungated).
.global usb_clock_on
.type usb_clock_on, @function
usb_clock_on:
    mov x0, #PERI_PDN0_CLR
    mov x1, #(1 << 10)
    b usb_peri_wr32

// usb_reset_pulse() — PERICFG bit29 set, 10 ms, clear.
.global usb_reset_pulse
.type usb_reset_pulse, @function
usb_reset_pulse:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    movz x19, #0x2000, lsl #16            // bit29 = 0x20000000
    mov x0, #0
    bl usb_peri_rd32
    orr x0, x0, x19
    mov x1, x0
    mov x0, #0
    bl usb_peri_wr32
    mov x0, #10000
    bl udelay
    mov x0, #0
    bl usb_peri_rd32
    bic x0, x0, x19
    mov x1, x0
    mov x0, #0
    bl usb_peri_wr32
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_phy_poweron_seq() — usb_phy_poweron() verbatim (minus the
// INFRA clock enables, see header).
.global usb_phy_poweron_seq
.type usb_phy_poweron_seq, @function
usb_phy_poweron_seq:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl usb_clock_on
    mov x0, #50
    bl udelay
    mov x0, #0x6B
    mov x1, #0x04
    bl uphy_clr8
    mov x0, #0x6E
    mov x1, #0x01
    bl uphy_clr8
    mov x0, #0x21
    mov x1, #0x03
    bl uphy_clr8
    mov x0, #0x1A
    mov x1, #0x80
    bl uphy_clr8
    mov x0, #0x22
    mov x1, #0x04
    bl uphy_set8
    mov x0, #0x22
    mov x1, #0x03
    bl uphy_clr8
    mov x0, #0x20
    mov x1, #0x10
    bl uphy_set8
    mov x0, #0x6A
    mov x1, #0x04
    bl uphy_clr8
    mov x0, #800
    bl udelay
    mov x0, #0x6C
    mov x1, #0x10
    bl uphy_clr8
    mov x0, #0x6C
    mov x1, #0x2E
    bl uphy_set8
    mov x0, #0x6D
    mov x1, #0x3E
    bl uphy_set8
    ldp x29, x30, [sp], #16
    ret

// usb_phy_init() — full unlock: clock ungate, IP reset pulse, PHY
// power-on, then L1INTM/INTRTXE/INTRUSBE per musb_otg_reset_usb.
.global usb_phy_init
.type usb_phy_init, @function
usb_phy_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl usb_clock_on
    bl usb_reset_pulse
    bl usb_phy_poweron_seq
    mov x0, #REG_L1INTM
    mov x1, #0x105
    bl usb_musb_wr32
    mov x0, #0x06                        // INTRTXE
    mov x1, #1
    bl usb_wr16
    mov x0, #0x0B                        // INTRUSBE
    mov x1, #0xF7
    bl usb_wr8
    ldp x29, x30, [sp], #16
    ret

#ifdef USB_EP0_TEST
// usb_phy_selftest() -> x0 = 0 pass, -1 fail.
.global usb_phy_selftest
.type usb_phy_selftest, @function
usb_phy_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    // Case 1: PERI clock ungate writes bit10 to PDN0_CLR (+0x10)
    adr x0, msg_up1
    bl uart_puts
    mov x0, #PERI_PDN0_CLR
    mov x1, #0
    bl usb_peri_wr32
    bl usb_clock_on
    mov x0, #PERI_PDN0_CLR
    bl usb_peri_rd32
    cmp x0, #(1 << 10)
    b.ne up_fail
    adr x0, msg_up_ok
    bl uart_puts

    // Case 2: reset pulse ends with bit29 clear, other bits preserved
    adr x0, msg_up2
    bl uart_puts
    mov x0, #0
    mov x1, #5
    bl usb_peri_wr32
    bl usb_reset_pulse
    mov x0, #0
    bl usb_peri_rd32
    cmp x0, #5
    b.ne up_fail
    adr x0, msg_up_ok
    bl uart_puts

    // Case 3: PHY power-on sequence against 0xFF-preset window
    adr x0, msg_up3
    bl uart_puts
    mov x19, #0
up_preset:
    cmp x19, #256
    b.hs up_preset_done
    mov x0, x19
    mov x1, #0xFF
    bl uphy_wr8
    add x19, x19, #1
    b up_preset
up_preset_done:
    bl usb_phy_poweron_seq
    mov x0, #0x6B
    bl uphy_rd8
    cmp x0, #0xFB
    b.ne up_fail
    mov x0, #0x6E
    bl uphy_rd8
    cmp x0, #0xFE
    b.ne up_fail
    mov x0, #0x21
    bl uphy_rd8
    cmp x0, #0xFC
    b.ne up_fail
    mov x0, #0x1A
    bl uphy_rd8
    cmp x0, #0x7F
    b.ne up_fail
    mov x0, #0x22
    bl uphy_rd8
    cmp x0, #0xFC
    b.ne up_fail
    mov x0, #0x6A
    bl uphy_rd8
    cmp x0, #0xFB
    b.ne up_fail
    mov x0, #0x6C
    bl uphy_rd8
    cmp x0, #0xEF
    b.ne up_fail
    mov x0, #0x6D
    bl uphy_rd8
    cmp x0, #0xFF
    b.ne up_fail
    adr x0, msg_up_ok
    bl uart_puts

    mov x0, #0
    b up_ret
up_fail:
    adr x0, msg_up_fail
    bl uart_puts
    mov x0, #-1
up_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#endif // USB_EP0_TEST

.section .rodata
msg_up1: .asciz "usbtest: phy-clock ..."
msg_up2: .asciz "usbtest: phy-reset ..."
msg_up3: .asciz "usbtest: phy-poweron ..."
msg_up_ok:   .asciz " ok\r\n"
msg_up_fail: .asciz " FAIL\r\n"
