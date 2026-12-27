// hal/usb_dma.S — Mentor HSDMA endpoint DMA programming (#58).
//
// Register map and programming sequence mirror musbhsdma.c
// (configure_channel + dma_channel_release):
//   channel regs at USB0+0x200 + ch*0x10: CONTROL(+4, 16-bit),
//   ADDRESS(+8, 32-bit), COUNT(+0xC, 32-bit); shared INTR at +0x200.
//   CONTROL = ENABLE | IRQENABLE | (TRANSMIT) | (MODE1) |
//             (ep << 4) | (BURSTMODE_INCR16 << 9), written LAST
//   ("this should start things" — kernel writes addr/count first).
// Endpoint CSR handling mirrors the gadget DMA paths: TX clears
// AUTOSET and sets DMAENAB; RX sets AUTOCLEAR then DMAENAB, plus
// DMAMODE for mode-1 transfers; abort clears in the kernel's order
// (DMAENAB before DMAMODE on TX).
//
// Completion is polled on the HSDMA INTR bit (write-back acked),
// matching the interrupt handler's read/clear pattern. The MTK
// QMU/GPD engine (mtk_qmu.c) is NOT programmed here: its base
// offset MUSB_QMUBASE is defined nowhere in the local kernel
// sources (full-tree scan), so the QMU path stays a documented
// gap; this HSDMA path is the fully-grounded Mentor engine.
//
// Register access reuses usb_rd16/wr16/rd32/wr32 from
// hal/usb_ep0.S; USB_EP0_TEST fakes the DMA window and raises the
// channel INTR bit instantly on CONTROL.ENABLE writes.

.equ REG_TXCSR,   0x12
.equ REG_RXCSR,   0x16
.equ DMA_INTR_OFF, 0x200

.equ TXCSR_AUTOSET,  0x8000
.equ TXCSR_DMAENAB,  0x1000
.equ TXCSR_DMAMODE,  0x0400

.equ RXCSR_AUTOCLEAR, 0x8000
.equ RXCSR_DMAENAB,   0x2000
.equ RXCSR_DMAMODE,   0x0800

.equ HSDMA_ENABLE,   (1 << 0)
.equ HSDMA_TRANSMIT, (1 << 1)
.equ HSDMA_MODE1,    (1 << 2)
.equ HSDMA_IRQEN,    (1 << 3)
.equ HSDMA_BURST_INCR16, (3 << 9)

.equ DMA_POLL_MAX, 10000

.section .text
.align 4

// dma_ctrl_off(w0 = ch) -> x0 = CONTROL offset. Leaf.
.type dma_ctrl_off, @function
dma_ctrl_off:
    mov x9, x0
    lsl x9, x9, #4
    mov x0, #0x204
    add x0, x0, x9
    ret

// usb_dma_program(x0 = ep, w1 = ch, w2 = tx, w3 = mode1,
//                 x4 = addr, w5 = len) -> x0 = 0.
// Programs endpoint CSR + HSDMA channel regs (addr/count/control).
.global usb_dma_program
.type usb_dma_program, @function
usb_dma_program:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                        // ep
    mov x20, x1                        // ch
    mov x21, x2                        // tx
    mov x22, x3                        // mode1
    mov x23, x4                        // addr
    mov x24, x5                        // len
    mov x0, x19
    bl usb_ep_select
    cbnz x21, dma_tx_csr
    // RX CSR: AUTOCLEAR, then DMAENAB, then DMAMODE if mode1
    mov x0, #REG_RXCSR
    bl usb_rd16
    orr x0, x0, #RXCSR_AUTOCLEAR
    mov x9, x0
    mov x0, #REG_RXCSR
    mov x1, x9
    bl usb_wr16
    mov x0, #REG_RXCSR
    bl usb_rd16
    orr x0, x0, #RXCSR_DMAENAB
    mov x9, x0
    mov x0, #REG_RXCSR
    mov x1, x9
    bl usb_wr16
    cbz x22, dma_hw_regs
    mov x0, #REG_RXCSR
    bl usb_rd16
    orr x0, x0, #RXCSR_DMAMODE
    mov x9, x0
    mov x0, #REG_RXCSR
    mov x1, x9
    bl usb_wr16
    b dma_hw_regs
dma_tx_csr:
    mov x0, #REG_TXCSR
    bl usb_rd16
    movz x9, #0x7FFF                   // Clear AUTOSET only; DMAENAB set below
    and x0, x0, x9
    orr x0, x0, #TXCSR_DMAENAB
    mov x9, x0
    mov x0, #REG_TXCSR
    mov x1, x9
    bl usb_wr16
dma_hw_regs:
    // ADDRESS (32-bit) then COUNT (32-bit), then CONTROL
    mov x9, x20
    lsl x9, x9, #4
    mov x0, #0x208
    add x0, x0, x9
    mov x1, x23
    bl usb_wr32
    mov x9, x20
    lsl x9, x9, #4
    mov x0, #0x20C
    add x0, x0, x9
    mov x1, x24
    bl usb_wr32
    mov x10, #HSDMA_BURST_INCR16
    mov x11, x19
    lsl x11, x11, #4
    orr x10, x10, x11
    movz x11, #(HSDMA_ENABLE | HSDMA_IRQEN)
    orr x10, x10, x11
    cbz x21, dma_ctrl_txbit
    orr x10, x10, #HSDMA_TRANSMIT
dma_ctrl_txbit:
    cbz x22, dma_ctrl_go
    orr x10, x10, #HSDMA_MODE1
dma_ctrl_go:
    mov x0, x20
    bl dma_ctrl_off
    mov x1, x10
    bl usb_wr16
    mov x0, #0
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_dma_poll_done(w0 = ch) -> x0 = 1 done (INTR acked), 0 timeout.
.global usb_dma_poll_done
.type usb_dma_poll_done, @function
usb_dma_poll_done:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, #DMA_POLL_MAX
dmap_loop:
    mov x0, #DMA_INTR_OFF
    bl usb_rd16
    mov x9, #1
    lsl x9, x9, x19
    tst x0, x9
    b.ne dmap_done
    mov x0, #1
    stp x20, xzr, [sp, #-16]!
    bl udelay
    ldp x20, xzr, [sp], #16
    subs x20, x20, #1
    b.ne dmap_loop
    mov x0, #0
    b dmap_ret
dmap_done:
    mov x0, #DMA_INTR_OFF
    mov x1, #1
    lsl x1, x1, x19
    bl usb_wr16
    mov x0, #1
dmap_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_dma_abort(x0 = ep, w1 = ch, w2 = tx) — release sequence
// mirror: CSR DMA bits cleared in kernel order, then
// CONTROL=ADDR=COUNT=0.
.global usb_dma_abort
.type usb_dma_abort, @function
usb_dma_abort:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x19
    bl usb_ep_select
    cbnz x21, dmab_tx
    mov x0, #REG_RXCSR
    bl usb_rd16
    movz x9, #0x57FF                   // ~(AUTOCLEAR|DMAENAB|DMAMODE)
    and x0, x0, x9
    mov x22, x0
    mov x0, #REG_RXCSR
    mov x1, x22
    bl usb_wr16
    b dmab_hw
dmab_tx:
    mov x0, #REG_TXCSR
    bl usb_rd16
    movz x9, #0x6FFF                   // ~(AUTOSET|DMAENAB)
    and x0, x0, x9
    mov x22, x0
    mov x0, #REG_TXCSR
    mov x1, x22
    bl usb_wr16
    movz x9, #0xFBFF                   // ~DMAMODE (second write, kernel order)
    and x22, x22, x9
    mov x0, #REG_TXCSR
    mov x1, x22
    bl usb_wr16
dmab_hw:
    mov x0, x20
    bl dma_ctrl_off
    mov x1, #0
    bl usb_wr16
    mov x9, x20
    lsl x9, x9, #4
    mov x0, #0x208
    add x0, x0, x9
    mov x1, #0
    bl usb_wr32
    mov x9, x20
    lsl x9, x9, #4
    mov x0, #0x20C
    add x0, x0, x9
    mov x1, #0
    bl usb_wr32
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

#ifdef USB_EP0_TEST
// usb_dma_selftest() -> x0 = 0 pass, -1 fail.
.global usb_dma_selftest
.type usb_dma_selftest, @function
usb_dma_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Case 1: TX program EP3 ch0 (mode0)
    adr x0, msg_dm1
    bl uart_puts
    mov x0, #3
    mov w1, #0
    mov w2, #1
    mov w3, #0
    movz x4, #0x0000
    movk x4, #0x4009, lsl #16          // addr 0x40090000
    mov w5, #128
    bl usb_dma_program
    mov x0, #0x208
    bl usb_rd32
    movz x9, #0x0000
    movk x9, #0x4009, lsl #16
    cmp x0, x9
    b.ne dm_fail
    mov x0, #0x20C
    bl usb_rd32
    cmp x0, #128
    b.ne dm_fail
    mov x0, #0x204
    bl usb_rd16
    cmp x0, #0x63B
    b.ne dm_fail
    mov x0, #REG_TXCSR
    bl usb_rd16
    tst x0, #TXCSR_DMAENAB
    b.eq dm_fail
    tst x0, #TXCSR_AUTOSET
    b.ne dm_fail
    mov w0, #0
    bl usb_dma_poll_done
    cbz x0, dm_fail
    adr x0, msg_dm_ok
    bl uart_puts

    // Case 2: RX program EP2 ch1 (mode1)
    adr x0, msg_dm2
    bl uart_puts
    mov x0, #2
    mov w1, #1
    mov w2, #0
    mov w3, #1
    movz x4, #0x1000
    movk x4, #0x4009, lsl #16          // addr 0x40091000
    mov w5, #64
    bl usb_dma_program
    mov x0, #0x218                     // ADDR ch1 = 0x208+0x10
    bl usb_rd32
    movz x9, #0x1000
    movk x9, #0x4009, lsl #16
    cmp x0, x9
    b.ne dm_fail
    mov x0, #0x21C
    bl usb_rd32
    cmp x0, #64
    b.ne dm_fail
    mov x0, #0x214                     // CONTROL ch1 = 0x204+0x10
    bl usb_rd16
    cmp x0, #0x62D
    b.ne dm_fail
    mov x0, #REG_RXCSR
    bl usb_rd16
    movz x9, #0xA800
    and x0, x0, x9
    cmp x0, x9
    b.ne dm_fail
    mov w0, #1
    bl usb_dma_poll_done
    cbz x0, dm_fail
    adr x0, msg_dm_ok
    bl uart_puts

    // Case 3: abort EP3 ch0
    adr x0, msg_dm3
    bl uart_puts
    mov x0, #3
    mov w1, #0
    mov w2, #1
    bl usb_dma_abort
    mov x0, #0x208
    bl usb_rd32
    cbnz x0, dm_fail
    mov x0, #0x20C
    bl usb_rd32
    cbnz x0, dm_fail
    mov x0, #0x204
    bl usb_rd16
    cbnz x0, dm_fail
    mov x0, #REG_TXCSR
    bl usb_rd16
    tst x0, #TXCSR_DMAENAB
    b.ne dm_fail
    adr x0, msg_dm_ok
    bl uart_puts

    mov x0, #0
    b dm_ret
dm_fail:
    adr x0, msg_dm_fail
    bl uart_puts
    mov x0, #-1
dm_ret:
    ldp x29, x30, [sp], #16
    ret
#endif // USB_EP0_TEST

.section .rodata
msg_dm1: .asciz "usbtest: dma-tx ..."
msg_dm2: .asciz "usbtest: dma-rx ..."
msg_dm3: .asciz "usbtest: dma-abort ..."
msg_dm_ok:   .asciz " ok\r\n"
msg_dm_fail: .asciz " FAIL\r\n"
