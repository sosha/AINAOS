// hal/usb_bc12.S — BC1.2 charger-type detection via MT6332 PMIC
// comparator (#58 Phase 3; kernel pmic_chr_type_det.c analogue).
//
// Register programming mirrors hw_bc12_*() in the kernel BSP:
// all control fields live in MT6332 CORE_CON0 (PMIC offset 0x34):
//   VSRC_EN[1:0]@0, VREF_VTH[1:0]@2, IPU_EN[1:0]@4, IPD_EN[1:0]@6,
//   CMP_EN[1:0]@8, BIAS_EN@10, BB_CTRL@11
// CMP_OUT is STA_CON0 (offset 0x54) bit0; BC12_RST is CHR_CON16
// (offset 0x164) bit0; the E1/E2 CID variant (HWCID offset 0x00 ==
// 0x3210 for E1) swaps the IPU/IPD/CMP/VSRC encodings per step.
// Detection: DCD -> (A1: Apple 2.1A / nonstandard) or (A2 -> B2:
// standard charger / charging host, else standard host SDP).
// USB-side switching is Charger_Detect_Init/Release from
// usb20_phy.c: clock on, 50 us, PHY 0x1A BC11_SW_EN set/clear.
//
// PMIC access goes through PWRAP (pwrap_read16/write16) at
// adr = 0x8000 + (pmic_offset << 1), the charger_hal.S convention.
// USB_EP0_TEST builds use a fake PMIC register file with a
// scripted CMP_OUT sequence (usb_fake_bc12_script) so each FSM
// branch is exercised on QEMU.

.equ PMIC_CORE_CON0, 0x8068              // 0x8000 + (0x34 << 1)
.equ PMIC_STA_CON0,  0x80A8              // 0x8000 + (0x54 << 1)
.equ PMIC_CHR_CON16, 0x82C8              // 0x8000 + (0x164 << 1)
.equ PMIC_HWCID,     0x8000              // 0x8000 + (0x00 << 1)

.equ BC12_E1_CID,    0x3210

// return types (kernel CHARGER_TYPE names in comments)
.equ BC12_UNKNOWN, 0                     // CHARGER_UNKNOWN
.equ BC12_SDP,     1                     // STANDARD_HOST
.equ BC12_CDP,     2                     // CHARGING_HOST
.equ BC12_DCP,     3                     // STANDARD_CHARGER
.equ BC12_NONSTD,  4                     // NONSTANDARD_CHARGER
.equ BC12_APPLE21, 5                     // APPLE_2_1A_CHARGER

.section .bss
.balign 8
#ifdef USB_EP0_TEST
g_bc12_fake_regs:  .skip 1024           // 16-bit cells by PMIC offset
g_bc12_script:     .skip 8              // scripted CMP_OUT bits
g_bc12_script_pos: .skip 8
#endif

.section .text
.align 4

// bc12_pm_rd(x0 = pwrap adr) -> x0 = data or -1. Leaf-ish.
.type bc12_pm_rd, @function
bc12_pm_rd:
#ifdef USB_EP0_TEST
    movz x10, #0x80A8
    cmp x0, x10
    b.ne bc12_rd_cell
    // STA_CON0: scripted CMP_OUT sequence
    stp x19, xzr, [sp, #-16]!
    adrp x19, g_bc12_script_pos
    add x19, x19, :lo12:g_bc12_script_pos
    ldr x9, [x19]
    cmp x9, #4
    b.hs bc12_rd_script_last
    adrp x10, g_bc12_script
    add x10, x10, :lo12:g_bc12_script
    ldrb w0, [x10, x9]
    add x9, x9, #1
    str x9, [x19]
    b bc12_rd_ret
bc12_rd_script_last:
    adrp x10, g_bc12_script
    add x10, x10, :lo12:g_bc12_script
    ldrb w0, [x10, #3]
bc12_rd_ret:
    ldp x19, xzr, [sp], #16
    ret
bc12_rd_cell:
    adrp x9, g_bc12_fake_regs
    add x9, x9, :lo12:g_bc12_fake_regs
    lsr x0, x0, #1
    and x0, x0, #0x1FFF
    ldrh w0, [x9, x0, lsl #1]
    ret
#elif defined(PLATFORM_MT6795)
    b pwrap_read16
#else
    mov x0, #-1
    ret
#endif

// bc12_pm_wr(x0 = pwrap adr, x1 = val) -> x0 = 0/-1. Leaf-ish.
.type bc12_pm_wr, @function
bc12_pm_wr:
#ifdef USB_EP0_TEST
    adrp x9, g_bc12_fake_regs
    add x9, x9, :lo12:g_bc12_fake_regs
    lsr x10, x0, #1
    and x10, x10, #0x1FFF
    strh w1, [x9, x10, lsl #1]
    mov x0, #0
    ret
#elif defined(PLATFORM_MT6795)
    b pwrap_write16
#else
    mov x0, #-1
    ret
#endif

// bc12_set_field(x0 = adr, w1 = shift, w2 = mask, w3 = val)
// PMIC[adr] = (PMIC[adr] & ~(mask<<shift)) | (val<<shift).
.type bc12_set_field, @function
bc12_set_field:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov w20, w1
    mov w21, w2
    mov w22, w3
    bl bc12_pm_rd
    mov x9, x21
    lsl x9, x9, x20
    bic x10, x0, x9
    mov x9, x22
    lsl x9, x9, x20
    orr x10, x10, x9
    mov x0, x19
    mov x1, x10
    bl bc12_pm_wr
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// bc12_is_e1() -> x0 = 1 if MT6332 HWCID == E1 code (0x3210).
.type bc12_is_e1, @function
bc12_is_e1:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #PMIC_HWCID
    bl bc12_pm_rd
    movz x9, #BC12_E1_CID
    cmp x0, x9
    cset x0, eq
    ldp x29, x30, [sp], #16
    ret

// bc12_field(x0 = adr, w1 = shift, w2 = mask, w3 = val_e1, w4 = val_e2)
// Sets the field to val_e1 on E1 silicon, val_e2 otherwise (the
// kernel's per-step CID-conditional encodings).
.type bc12_field, @function
bc12_field:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, xzr, [sp, #-16]!
    mov x19, x0
    mov w20, w1
    mov w21, w2
    mov w22, w4                        // val_e2 (default)
    mov x23, x3                        // val_e1 (x3 survives nothing)
    bl bc12_is_e1
    cbz x0, bc12_field_go
    mov x22, x23
bc12_field_go:
    mov x0, x19
    mov w1, w20
    mov w2, w21
    mov w3, w22
    bl bc12_set_field
    ldp x23, xzr, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// Charger_Detect_Init equivalent (usb20_phy.c): clock on, 50 us,
// BC11_SW_EN on.
.type bc12_hw_on, @function
bc12_hw_on:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl usb_clock_on
    mov x0, #50
    bl udelay
    mov x0, #0x1A
    mov x1, #0x80
    bl uphy_set8
    ldp x29, x30, [sp], #16
    ret

// Charger_Detect_Release equivalent: BC11_SW_EN off, 1 us, clock off.
.type bc12_hw_off, @function
bc12_hw_off:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #0x1A
    mov x1, #0x80
    bl uphy_clr8
    mov x0, #1
    bl udelay
    bl usb_clock_off
    ldp x29, x30, [sp], #16
    ret

// bc12_cmp_out() -> x0 = STA_CON0.CMP_OUT bit.
.type bc12_cmp_out, @function
bc12_cmp_out:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #PMIC_STA_CON0
    bl bc12_pm_rd
    and x0, x0, #1
    ldp x29, x30, [sp], #16
    ret

// hw_bc12_init()
.type bc12_step_init, @function
bc12_step_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    movz x0, #0x93E0
    movk x0, #0x0004, lsl #16          // 300000 us
    bl udelay
    bl bc12_hw_on
    // BIAS=1 VSRC=0 VREF=0 CMP=0 IPU=0 IPD=0 (kernel order)
    mov x0, #PMIC_CORE_CON0
    mov w1, #10
    mov w2, #1
    mov w3, #1
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #0
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #2
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #8
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #4
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #6
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CHR_CON16
    mov w1, #0
    mov w2, #1
    mov w3, #1
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #11
    mov w2, #1
    mov w3, #1
    bl bc12_set_field
    mov x0, #50000
    bl udelay
    ldp x29, x30, [sp], #16
    ret

// hw_bc12_DCD() -> CMP_OUT
.type bc12_step_dcd, @function
bc12_step_dcd:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov x0, #PMIC_CORE_CON0            // IPU: E1?1:2
    mov w1, #4
    mov w2, #3
    mov w3, #1
    mov w4, #2
    bl bc12_field
    mov x0, #PMIC_CORE_CON0            // IPD: E1?2:1
    mov w1, #6
    mov w2, #3
    mov w3, #2
    mov w4, #1
    bl bc12_field
    mov x0, #PMIC_CORE_CON0            // VREF=1
    mov w1, #2
    mov w2, #3
    mov w3, #1
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0            // CMP: E1?1:2
    mov w1, #8
    mov w2, #3
    mov w3, #1
    mov w4, #2
    bl bc12_field
    movz x0, #0x3880
    movk x0, #0x0001, lsl #16          // 80000 us
    bl udelay
    bl bc12_cmp_out
    mov x19, x0
    mov x0, #PMIC_CORE_CON0            // IPU=0 IPD=0 CMP=0 VREF=0
    mov w1, #4
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #6
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #8
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #2
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, x19
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// hw_bc12_stepA1() -> CMP_OUT
.type bc12_step_a1, @function
bc12_step_a1:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov x0, #PMIC_CORE_CON0            // IPD: E1?2:1
    mov w1, #6
    mov w2, #3
    mov w3, #2
    mov w4, #1
    bl bc12_field
    mov x0, #PMIC_CORE_CON0            // CMP: E1?2:1
    mov w1, #8
    mov w2, #3
    mov w3, #2
    mov w4, #1
    bl bc12_field
    movz x0, #0x3880
    movk x0, #0x0001, lsl #16          // 80000 us
    bl udelay
    bl bc12_cmp_out
    mov x19, x0
    mov x0, #PMIC_CORE_CON0
    mov w1, #6
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #8
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, x19
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// hw_bc12_stepA2() -> CMP_OUT
.type bc12_step_a2, @function
bc12_step_a2:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov x0, #PMIC_CORE_CON0            // VSRC: E1?1:2
    mov w1, #0
    mov w2, #3
    mov w3, #1
    mov w4, #2
    bl bc12_field
    mov x0, #PMIC_CORE_CON0            // IPD: E1?2:1
    mov w1, #6
    mov w2, #3
    mov w3, #2
    mov w4, #1
    bl bc12_field
    mov x0, #PMIC_CORE_CON0            // CMP: E1?2:1
    mov w1, #8
    mov w2, #3
    mov w3, #2
    mov w4, #1
    bl bc12_field
    movz x0, #0x3880
    movk x0, #0x0001, lsl #16          // 80000 us
    bl udelay
    bl bc12_cmp_out
    mov x19, x0
    mov x0, #PMIC_CORE_CON0
    mov w1, #0
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #6
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #8
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, x19
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// hw_bc12_stepB2() -> CMP_OUT
.type bc12_step_b2, @function
bc12_step_b2:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov x0, #PMIC_CORE_CON0            // IPU: E1?1:2
    mov w1, #4
    mov w2, #3
    mov w3, #1
    mov w4, #2
    bl bc12_field
    mov x0, #PMIC_CORE_CON0            // VREF=1
    mov w1, #2
    mov w2, #3
    mov w3, #1
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0            // CMP: E1?2:1
    mov w1, #8
    mov w2, #3
    mov w3, #2
    mov w4, #1
    bl bc12_field
    movz x0, #0x3880
    movk x0, #0x0001, lsl #16          // 80000 us
    bl udelay
    bl bc12_cmp_out
    mov x19, x0
    mov x0, #PMIC_CORE_CON0
    mov w1, #4
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #8
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #2
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, x19
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// hw_bc12_done()
.type bc12_step_done, @function
bc12_step_done:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #PMIC_CORE_CON0            // VSRC=0 VREF=0 CMP=0 IPU=0 IPD=0 BIAS=0
    mov w1, #0
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #2
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #8
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #4
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #6
    mov w2, #3
    mov w3, #0
    bl bc12_set_field
    mov x0, #PMIC_CORE_CON0
    mov w1, #10
    mov w2, #1
    mov w3, #0
    bl bc12_set_field
    bl bc12_hw_off
    ldp x29, x30, [sp], #16
    ret

// usb_bc12_detect() -> x0 = BC12_* charger type (kernel FSM).
.global usb_bc12_detect
.type usb_bc12_detect, @function
usb_bc12_detect:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov x19, #BC12_UNKNOWN
    bl bc12_step_init
    bl bc12_step_dcd
    cmp x0, #1
    b.eq bc12_dcd_yes
    bl bc12_step_a2
    cmp x0, #1
    b.ne bc12_is_sdp
    bl bc12_step_b2
    cmp x0, #1
    b.eq bc12_is_dcp
    mov x19, #BC12_CDP
    b bc12_detect_done
bc12_is_dcp:
    mov x19, #BC12_DCP
    b bc12_detect_done
bc12_is_sdp:
    mov x19, #BC12_SDP
    b bc12_detect_done
bc12_dcd_yes:
    bl bc12_step_a1
    cmp x0, #1
    b.eq bc12_is_apple
    mov x19, #BC12_NONSTD
    b bc12_detect_done
bc12_is_apple:
    mov x19, #BC12_APPLE21
bc12_detect_done:
    bl bc12_step_done
    mov x0, x19
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

#ifdef USB_EP0_TEST
// usb_fake_bc12_script(w0 = packed bits in consumption order:
// b0=DCD, b1=second step (A1 if DCD else A2), b2=B2)
.global usb_fake_bc12_script
.type usb_fake_bc12_script, @function
usb_fake_bc12_script:
    adrp x9, g_bc12_script
    add x9, x9, :lo12:g_bc12_script
    and w10, w0, #1
    strb w10, [x9, #0]
    lsr w10, w0, #1
    and w10, w10, #1
    strb w10, [x9, #1]
    lsr w10, w0, #2
    and w10, w10, #1
    strb w10, [x9, #2]
    strb wzr, [x9, #3]
    adrp x9, g_bc12_script_pos
    add x9, x9, :lo12:g_bc12_script_pos
    str xzr, [x9]
    ret

// usb_bc12_selftest() -> x0 = 0 pass, -1 fail.
.global usb_bc12_selftest
.type usb_bc12_selftest, @function
usb_bc12_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Case 1: SDP (DCD=0, A2=0) + final register state clean
    adr x0, msg_bc1
    bl uart_puts
    mov w0, #0x0
    bl usb_fake_bc12_script
    bl usb_bc12_detect
    cmp x0, #BC12_SDP
    b.ne bc_fail
    mov x0, #PMIC_CORE_CON0
    bl bc12_pm_rd
    movz x9, #0x07FF
    and x0, x0, x9
    cbnz x0, bc_fail
    mov x0, #PMIC_CORE_CON0
    bl bc12_pm_rd
    movz x9, #0x0800
    and x0, x0, x9
    cbz x0, bc_fail
    mov x0, #0x1A
    bl uphy_rd8
    tst x0, #0x80
    b.ne bc_fail
    adr x0, msg_bc_ok
    bl uart_puts

    // Case 2: DCP (DCD=0, A2=1, B2=1)
    adr x0, msg_bc2
    bl uart_puts
    mov w0, #0x6
    bl usb_fake_bc12_script
    bl usb_bc12_detect
    cmp x0, #BC12_DCP
    b.ne bc_fail
    adr x0, msg_bc_ok
    bl uart_puts

    // Case 3: CDP (DCD=0, A2=1, B2=0)
    adr x0, msg_bc3
    bl uart_puts
    mov w0, #0x2
    bl usb_fake_bc12_script
    bl usb_bc12_detect
    cmp x0, #BC12_CDP
    b.ne bc_fail
    adr x0, msg_bc_ok
    bl uart_puts

    // Case 4: Apple 2.1A (DCD=1, A1=1)
    adr x0, msg_bc4
    bl uart_puts
    mov w0, #0x3
    bl usb_fake_bc12_script
    bl usb_bc12_detect
    cmp x0, #BC12_APPLE21
    b.ne bc_fail
    adr x0, msg_bc_ok
    bl uart_puts

    // Case 5: nonstandard (DCD=1, A1=0)
    adr x0, msg_bc5
    bl uart_puts
    mov w0, #0x1
    bl usb_fake_bc12_script
    bl usb_bc12_detect
    cmp x0, #BC12_NONSTD
    b.ne bc_fail
    adr x0, msg_bc_ok
    bl uart_puts

    mov x0, #0
    b bc_ret
bc_fail:
    adr x0, msg_bc_fail
    bl uart_puts
    mov x0, #-1
bc_ret:
    ldp x29, x30, [sp], #16
    ret
#endif // USB_EP0_TEST

.section .rodata
msg_bc1: .asciz "usbtest: bc12-sdp ..."
msg_bc2: .asciz "usbtest: bc12-dcp ..."
msg_bc3: .asciz "usbtest: bc12-cdp ..."
msg_bc4: .asciz "usbtest: bc12-apple ..."
msg_bc5: .asciz "usbtest: bc12-nonstd ..."
msg_bc_ok:   .asciz " ok\r\n"
msg_bc_fail: .asciz " FAIL\r\n"
