// hal/usb_ep0.S — MUSB HDRC EP0 control-transfer engine (#58 Phase 3).
//
// Synchronous (poll-based) peripheral EP0 state machine mirroring the
// kernel gadget sequences (musb_gadget_ep0.c in the MTK BSP):
//   SETUP: read 8 bytes from FIFO0, ack SVDRXPKTRDY, poll RXPKTRDY==0
//   IN data: <=64 B chunks to FIFO0, TXPKTRDY (+DATAEND on last/short)
//   OUT data: read COUNT0 bytes, ack SVDRXPKTRDY (+DATAEND if short)
//   no-data: status IN = zero-length TXPKTRDY|DATAEND
//   unknown request: SENDSTALL
// Descriptors come from hal/usb_descriptors.S (Phase 2 blob). Register
// offsets/bits are MTK HDRC (mach/mt_musb_reg.h): FADDR+0x00, POWER+0x01,
// INTRTX+0x02, INTRRX+0x04, INTRTXE+0x06, INTRRXE+0x08, INTRUSB+0x0A,
// INTRUSBE+0x0B, INDEX+0x0E, CSR0+0x12 (indexed TXCSR), COUNT0+0x18,
// FIFO0+0x20, DEVCTL+0x60. USB0 is at 0x11200000.
//
// USB_EP0_TEST swaps the register block for a fake regfile + FIFO
// capture so tests/unit/test_usb_ep0.sh can drive full control
// transfers on QEMU (`usbtest` shell command runs the selftest).

.equ USB_BASE,     0x11200000
.equ REG_FADDR,    0x00
.equ REG_POWER,    0x01
.equ REG_INTRTXE,  0x06
.equ REG_INTRRXE,  0x08
.equ REG_INTRUSBE, 0x0B
.equ REG_INDEX,    0x0E
.equ REG_CSR0,     0x12
.equ REG_COUNT0,   0x18
.equ REG_FIFO0,    0x20

.equ CSR0_RXPKTRDY,    0x0001
.equ CSR0_TXPKTRDY,    0x0002
.equ CSR0_SENTSTALL,   0x0004
.equ CSR0_DATAEND,     0x0008
.equ CSR0_SETUPEND,    0x0010
.equ CSR0_SENDSTALL,   0x0020
.equ CSR0_SVDRXPKTRDY, 0x0040
.equ CSR0_SVDSETUPEND, 0x0080

.equ EP0_POLL_MAX,     10000

.section .bss
.balign 8
.global g_usb_ep0_config               // read by hal/usb_cdc.S bulk gate
g_usb_ep0_config:   .skip 8            // active configuration value
g_usb_ep0_linecode: .skip 8            // 7-byte CDC line coding state
#ifdef USB_EP0_TEST
g_usb_fake_regs:    .skip 128          // byte regs (FADDR/POWER/...)
g_usb_fake_csr0:    .skip 8
g_usb_fake_rxbuf:   .skip 64           // seeded SETUP/OUT bytes
g_usb_fake_rx_len:  .skip 8
g_usb_fake_rx_pos:  .skip 8
g_usb_fake_txbuf:   .skip 64           // FIFO0 write capture
g_usb_fake_tx_pos:  .skip 8
g_usb_fake_pkt:     .skip 64           // last completed TX packet
g_usb_fake_pktlen:  .skip 8
// Bulk-endpoint fake model (#58): INDEX-selected indexed regs, per-ep
// FIFO windows (FIFO0 + ep*4), and INTRTX/RX cells for the IRQ handler.
g_usb_fake_index:   .skip 8            // current INDEX selection
g_fake_idx16:       .skip 64           // 4 eps x 8 halfwords (0x10..0x1E)
g_fake_intr:        .skip 16           // INTRTX,INTRRX,INTRTXE,INTRRXE
g_fake_brx:         .skip 256          // bulk RX buffers 4x64
g_fake_brx_len:     .skip 32           // 4 x 8B
g_fake_brx_pos:     .skip 32
g_fake_btx:         .skip 256          // bulk TX FIFO capture 4x64
g_fake_btx_pos:     .skip 32
g_fake_bpkt:        .skip 256          // completed bulk packets 4x64
g_fake_bpktlen:     .skip 32
g_fake_dma:         .skip 256          // HSDMA window 0x200..0x2FF (#58 DMA)
#endif

.section .text
.align 4

// usb_rd8(x0 = off) -> x0 = byte. Leaf.
.global usb_rd8
.type usb_rd8, @function
usb_rd8:
#ifdef USB_EP0_TEST
    cmp x0, #REG_FIFO0
    b.lo rd8_notfifo
    sub x10, x0, #REG_FIFO0
    lsr x10, x10, #2                   // ep = (off - 0x20) / 4
    cmp x10, #4
    b.hs rd8_notfifo
    cbz x10, rd8_ep0fifo
    // bulk FIFO read: brx[ep][pos++]
    adrp x9, g_fake_brx_pos
    add x9, x9, :lo12:g_fake_brx_pos
    ldr x11, [x9, x10, lsl #3]
    stp x0, x10, [sp, #-16]!
    adrp x9, g_fake_brx_len
    add x9, x9, :lo12:g_fake_brx_len
    ldr x12, [x9, x10, lsl #3]
    ldp x0, x10, [sp], #16
    cmp x11, x12
    b.hs rd8_zero
    adrp x9, g_fake_brx
    add x9, x9, :lo12:g_fake_brx
    lsl x12, x10, #6
    add x9, x9, x12
    ldrb w0, [x9, x11]
    add x11, x11, #1
    stp x0, x10, [sp, #-16]!
    adrp x9, g_fake_brx_pos
    add x9, x9, :lo12:g_fake_brx_pos
    str x11, [x9, x10, lsl #3]
    ldp x0, x10, [sp], #16
    ret
rd8_zero:
    mov x0, #0
    ret
rd8_ep0fifo:
    adrp x9, g_usb_fake_rx_pos
    add x9, x9, :lo12:g_usb_fake_rx_pos
    ldr x10, [x9]
    adrp x9, g_usb_fake_rx_len
    add x9, x9, :lo12:g_usb_fake_rx_len
    ldr x11, [x9]
    cmp x10, x11
    b.hs rd8_zero
    adrp x9, g_usb_fake_rxbuf
    add x9, x9, :lo12:g_usb_fake_rxbuf
    ldrb w0, [x9, x10]
    add x10, x10, #1
    stp x0, x10, [sp, #-16]!
    adrp x9, g_usb_fake_rx_pos
    add x9, x9, :lo12:g_usb_fake_rx_pos
    str x10, [x9]
    ldp x0, x10, [sp], #16
    ret
rd8_notfifo:
    adrp x9, g_usb_fake_index
    add x9, x9, :lo12:g_usb_fake_index
    ldr x10, [x9]
    cbz x10, rd8_regs
    cmp x0, #0x10
    b.lo rd8_regs
    cmp x0, #0x20
    b.hs rd8_regs
    sub x11, x0, #0x10                 // 0..15
    and x12, x11, #1                   // byte lane
    lsr x11, x11, #1                   // halfword cell 0..7
    adrp x9, g_fake_idx16
    add x9, x9, :lo12:g_fake_idx16
    lsl x13, x10, #4                   // ep * 16 bytes
    add x9, x9, x13
    lsl x11, x11, #1
    add x9, x9, x11
    add x9, x9, x12
    ldrb w0, [x9]
    ret
rd8_regs:
    adrp x9, g_usb_fake_regs
    add x9, x9, :lo12:g_usb_fake_regs
    ldrb w0, [x9, x0]
    ret
#else
    movz x9, #USB_BASE & 0xFFFF
    movk x9, #(USB_BASE >> 16) & 0xFFFF, lsl #16
    ldrb w0, [x9, x0]
    ret
#endif

// usb_wr8(x0 = off, x1 = val). Leaf.
.global usb_wr8
.type usb_wr8, @function
usb_wr8:
#ifdef USB_EP0_TEST
    cmp x0, #REG_FIFO0
    b.lo wr8_notfifo
    sub x10, x0, #REG_FIFO0
    lsr x10, x10, #2                   // ep = (off - 0x20) / 4
    cmp x10, #4
    b.hs wr8_notfifo
    cbz x10, wr8_ep0fifo
    adrp x9, g_fake_btx_pos
    add x9, x9, :lo12:g_fake_btx_pos
    ldr x11, [x9, x10, lsl #3]
    cmp x11, #64
    b.hs wr8_done
    adrp x9, g_fake_btx
    add x9, x9, :lo12:g_fake_btx
    lsl x12, x10, #6
    add x9, x9, x12
    strb w1, [x9, x11]
    add x11, x11, #1
    adrp x9, g_fake_btx_pos
    add x9, x9, :lo12:g_fake_btx_pos
    str x11, [x9, x10, lsl #3]
    ret
wr8_ep0fifo:
    adrp x9, g_usb_fake_tx_pos
    add x9, x9, :lo12:g_usb_fake_tx_pos
    ldr x10, [x9]
    cmp x10, #64
    b.hs wr8_done
    adrp x9, g_usb_fake_txbuf
    add x9, x9, :lo12:g_usb_fake_txbuf
    strb w1, [x9, x10]
    add x10, x10, #1
    adrp x9, g_usb_fake_tx_pos
    add x9, x9, :lo12:g_usb_fake_tx_pos
    str x10, [x9]
wr8_done:
    ret
wr8_notfifo:
    cmp x0, #REG_INDEX
    b.ne wr8_regindex_done
    adrp x9, g_usb_fake_index
    add x9, x9, :lo12:g_usb_fake_index
    str x1, [x9]
    b wr8_regs                    // CAVEAT: also writes g_usb_fake_regs[0x0E];
                                  // the fake model latches INDEX in two places,
                                  // so reads of offset 0x0E return the last value
                                  // written (not a re-select; matches silicon here).
wr8_regindex_done:
    cmp x0, #0x0A                      // INTRUSB: write-1-to-clear
    b.ne wr8_notintrusb
    adrp x9, g_usb_fake_regs
    add x9, x9, :lo12:g_usb_fake_regs
    ldrb w10, [x9, x0]
    bic w10, w10, w1
    strb w10, [x9, x0]
    ret
wr8_notintrusb:
    adrp x9, g_usb_fake_index
    add x9, x9, :lo12:g_usb_fake_index
    ldr x10, [x9]
    cbz x10, wr8_regs
    cmp x0, #0x10
    b.lo wr8_regs
    cmp x0, #0x20
    b.hs wr8_regs
    sub x11, x0, #0x10
    and x12, x11, #1
    lsr x11, x11, #1
    adrp x9, g_fake_idx16
    add x9, x9, :lo12:g_fake_idx16
    lsl x13, x10, #4
    add x9, x9, x13
    lsl x11, x11, #1
    add x9, x9, x11
    add x9, x9, x12
    strb w1, [x9]
    ret
wr8_regs:
    adrp x9, g_usb_fake_regs
    add x9, x9, :lo12:g_usb_fake_regs
    strb w1, [x9, x0]
    ret
#else
    movz x9, #USB_BASE & 0xFFFF
    movk x9, #(USB_BASE >> 16) & 0xFFFF, lsl #16
    strb w1, [x9, x0]
    ret
#endif

// usb_rd16(x0 = off) -> x0 = halfword. Leaf.
.global usb_rd16
.type usb_rd16, @function
usb_rd16:
#ifdef USB_EP0_TEST
    adrp x9, g_usb_fake_index
    add x9, x9, :lo12:g_usb_fake_index
    ldr x10, [x9]
    cmp x0, #REG_CSR0
    b.ne rd16_notcsr0
    cbnz x10, rd16_indexed
    adrp x0, g_usb_fake_csr0
    add x0, x0, :lo12:g_usb_fake_csr0
    ldrh w0, [x0]
    ret
rd16_notcsr0:
    cmp x0, #REG_COUNT0
    b.ne rd16_notcount0
    cbnz x10, rd16_indexed
    adrp x0, g_usb_fake_rx_len
    add x0, x0, :lo12:g_usb_fake_rx_len
    ldr x0, [x0]
    ret
rd16_notcount0:
    cmp x0, #0x02
    b.lo rd16_zero
    cmp x0, #0x08
    b.hi rd16_notintr
    tst x0, #1
    b.ne rd16_zero                     // odd offsets (0x03..) unused
    sub x11, x0, #2
    lsr x11, x11, #1                   // cell 0..3
    adrp x9, g_fake_intr
    add x9, x9, :lo12:g_fake_intr
    ldrh w0, [x9, x11, lsl #1]
    ret
rd16_notintr:
    cmp x0, #0x10
    b.lo rd16_zero
    cmp x0, #0x20
    b.lo rd16_indexed
rd16_hi:
    cmp x0, #0x64
    b.eq rd16_regs16
    cmp x0, #0x66
    b.eq rd16_regs16
    cmp x0, #0x200
    b.lo rd16_zero
    cmp x0, #0x300
    b.hs rd16_zero
    sub x0, x0, #0x200
    adrp x9, g_fake_dma
    add x9, x9, :lo12:g_fake_dma
    ldrh w0, [x9, x0]
    ret
rd16_indexed:
    sub x11, x0, #0x10
    lsr x11, x11, #1                   // cell 0..7 (even offsets)
    adrp x9, g_fake_idx16
    add x9, x9, :lo12:g_fake_idx16
    lsl x12, x10, #4
    add x9, x9, x12
    ldrh w0, [x9, x11, lsl #1]
    ret
rd16_regs16:
    adrp x9, g_usb_fake_regs
    add x9, x9, :lo12:g_usb_fake_regs
    ldrh w0, [x9, x0]
    ret
rd16_zero:
    mov x0, #0
    ret
#else
    movz x9, #USB_BASE & 0xFFFF
    movk x9, #(USB_BASE >> 16) & 0xFFFF, lsl #16
    ldrh w0, [x9, x0]
    ret
#endif

// usb_wr16(x0 = off, x1 = val). Leaf; fake CSR0 writes model the
// hardware side effects the service loops poll for (TXPKTRDY
// auto-clear with packet capture, RXPKTRDY/SETUPEND clears).
// Bulk path (INDEX != 0): indexed TXCSR/RXCSR cells, TXPKTRDY packet
// snapshot into the per-ep capture, RXPKTRDY ack clear. INTRTX/RX
// writes are write-1-to-clear; INTRTXE/RXE store plainly.
.global usb_wr16
.type usb_wr16, @function
usb_wr16:
#ifdef USB_EP0_TEST
    stp x19, x20, [sp, #-16]!
    mov w19, w1                        // val
    mov x20, x0                        // off
    adrp x9, g_usb_fake_index
    add x9, x9, :lo12:g_usb_fake_index
    ldr x10, [x9]                      // index
    cmp x20, #REG_CSR0
    b.ne uw16_notcsr0
    cbnz x10, uw16_indexed
    // ---- EP0 CSR0 ----
    adrp x9, g_usb_fake_csr0
    add x9, x9, :lo12:g_usb_fake_csr0
    strh w19, [x9]
    tst w19, #CSR0_SVDRXPKTRDY
    b.eq uw16_csr0_svdsetupend
    ldrh w11, [x9]
    bic w11, w11, #CSR0_RXPKTRDY
    strh w11, [x9]
uw16_csr0_svdsetupend:
    tst w19, #CSR0_SVDSETUPEND
    b.eq uw16_csr0_tx
    ldrh w11, [x9]
    bic w11, w11, #CSR0_SETUPEND
    strh w11, [x9]
uw16_csr0_tx:
    tst w19, #CSR0_TXPKTRDY
    b.eq uw16_done
    // snapshot FIFO capture as the completed packet
    stp x19, x20, [sp, #-16]!
    adrp x20, g_usb_fake_tx_pos
    add x20, x20, :lo12:g_usb_fake_tx_pos
    ldr x11, [x20]
    adrp x12, g_usb_fake_pktlen
    add x12, x12, :lo12:g_usb_fake_pktlen
    str x11, [x12]
    adrp x12, g_usb_fake_txbuf
    add x12, x12, :lo12:g_usb_fake_txbuf
    adrp x13, g_usb_fake_pkt
    add x13, x13, :lo12:g_usb_fake_pkt
    mov x14, #0
uw16_snap_loop:
    cmp x14, x11
    b.hs uw16_snap_done
    ldrb w15, [x12, x14]
    strb w15, [x13, x14]
    add x14, x14, #1
    b uw16_snap_loop
uw16_snap_done:
    str xzr, [x20]
    ldp x19, x20, [sp], #16
    adrp x9, g_usb_fake_csr0
    add x9, x9, :lo12:g_usb_fake_csr0
    ldrh w11, [x9]
    bic w11, w11, #CSR0_TXPKTRDY
    strh w11, [x9]
    b uw16_done
uw16_notcsr0:
    cmp x20, #0x02
    b.lo uw16_done
    cmp x20, #0x08
    b.hi uw16_notintr
    tst x20, #1
    b.ne uw16_done
    sub x11, x20, #2
    lsr x11, x11, #1                   // cell 0..3
    cmp x11, #2
    b.hs uw16_intr_store               // INTRTXE/RXE: plain store
    // INTRTX/INTRRX: write-1-to-clear
    adrp x9, g_fake_intr
    add x9, x9, :lo12:g_fake_intr
    ldrh w12, [x9, x11, lsl #1]
    bic w12, w12, w19
    strh w12, [x9, x11, lsl #1]
    b uw16_done
uw16_intr_store:
    adrp x9, g_fake_intr
    add x9, x9, :lo12:g_fake_intr
    strh w19, [x9, x11, lsl #1]
    b uw16_done
uw16_notintr:
    cmp x20, #0x10
    b.lo uw16_done
    cmp x20, #0x64
    b.eq uw16_regs16
    cmp x20, #0x66
    b.eq uw16_regs16
    cmp x20, #0x200
    b.lo uw16_notdma
    cmp x20, #0x300
    b.hs uw16_done
    // HSDMA window: INTR (0x200) is write-1-to-clear; CONTROL writes
    // with ENABLE set raise the channel INTR bit (instant engine).
    cmp x20, #0x200
    b.ne uw16_dma_store
    adrp x9, g_fake_dma
    add x9, x9, :lo12:g_fake_dma
    ldrh w11, [x9]
    bic w11, w11, w19
    strh w11, [x9]
    b uw16_done
uw16_dma_store:
    sub x11, x20, #0x200
    adrp x9, g_fake_dma
    add x9, x9, :lo12:g_fake_dma
    strh w19, [x9, x11]
    and x12, x11, #0xF
    cmp x12, #4
    b.ne uw16_done
    tst w19, #1                        // CONTROL.ENABLE
    b.eq uw16_done
    sub x13, x11, #4
    lsr x13, x13, #4                   // channel = (off-0x204)/0x10
    cmp x13, #8
    b.hs uw16_done
    ldrh w11, [x9]
    mov x14, #1
    lsl x14, x14, x13
    orr w11, w11, w14
    strh w11, [x9]
    b uw16_done
uw16_notdma:
    cmp x20, #0x20
    b.hs uw16_done
uw16_indexed:
    sub x11, x20, #0x10
    lsr x11, x11, #1                   // cell
    adrp x9, g_fake_idx16
    add x9, x9, :lo12:g_fake_idx16
    lsl x12, x10, #4
    add x9, x9, x12
    strh w19, [x9, x11, lsl #1]
    cmp x20, #REG_CSR0                 // TXCSR (0x12): snapshot on TXPKTRDY
    b.ne uw16_not_txcsr
    tst w19, #1                        // TXCSR_TXPKTRDY
    b.eq uw16_done
    stp x19, x20, [sp, #-16]!
    // len = btx_pos[ep]
    adrp x12, g_fake_btx_pos
    add x12, x12, :lo12:g_fake_btx_pos
    ldr x13, [x12, x10, lsl #3]
    adrp x14, g_fake_bpktlen
    add x14, x14, :lo12:g_fake_bpktlen
    str x13, [x14, x10, lsl #3]
    adrp x14, g_fake_btx
    add x14, x14, :lo12:g_fake_btx
    lsl x15, x10, #6
    add x14, x14, x15
    adrp x15, g_fake_bpkt
    add x15, x15, :lo12:g_fake_bpkt
    mov x17, x10
    lsl x17, x17, #6
    add x15, x15, x17                  // dest = bpkt[ep]
    mov x16, #0
uw16_bs_loop:
    cmp x16, x13
    b.hs uw16_bs_done
    ldrb w17, [x14, x16]
    strb w17, [x15, x16]
    add x16, x16, #1
    b uw16_bs_loop
uw16_bs_done:
    // x10 still holds ep (no calls were made in the snapshot loop)
    adrp x12, g_fake_btx_pos
    add x12, x12, :lo12:g_fake_btx_pos
    str xzr, [x12, x10, lsl #3]
    ldp x19, x20, [sp], #16
    // bic TXPKTRDY in the TXCSR cell (cell 1) we just wrote
    adrp x9, g_fake_idx16
    add x9, x9, :lo12:g_fake_idx16
    lsl x11, x10, #4
    add x9, x9, x11
    ldrh w11, [x9, #2]
    bic w11, w11, #1
    strh w11, [x9, #2]
    b uw16_done
uw16_not_txcsr:
    cmp x20, #0x16                     // RXCSR: ack clears RXPKTRDY
    b.ne uw16_done
    tst w19, #1
    b.eq uw16_done
    ldrh w11, [x9, #6]                 // RXCSR cell 3 (x11 held the cell
    bic w11, w11, #1                   // index but is clobbered by the
    strh w11, [x9, #6]                 // load; use the fixed offset)
    b uw16_done
uw16_regs16:
    adrp x9, g_usb_fake_regs
    add x9, x9, :lo12:g_usb_fake_regs
    strh w19, [x9, x20]
uw16_done:
    ldp x19, x20, [sp], #16
    ret
#else
    movz x9, #USB_BASE & 0xFFFF
    movk x9, #(USB_BASE >> 16) & 0xFFFF, lsl #16
    strh w1, [x9, x0]
    ret
#endif

// usb_rd32(x0 = off) -> x0 = word at USB0+off. Leaf. (HSDMA regs.)
.global usb_rd32
.type usb_rd32, @function
usb_rd32:
#ifdef USB_EP0_TEST
    cmp x0, #0x200
    b.lo rd32_zero
    cmp x0, #0x300
    b.hs rd32_zero
    sub x0, x0, #0x200
    adrp x9, g_fake_dma
    add x9, x9, :lo12:g_fake_dma
    ldr w0, [x9, x0]
    ret
rd32_zero:
    mov x0, #0
    ret
#else
    movz x9, #USB_BASE & 0xFFFF
    movk x9, #(USB_BASE >> 16) & 0xFFFF, lsl #16
    ldr w0, [x9, x0]
    ret
#endif

// usb_wr32(x0 = off, x1 = val). Leaf.
.global usb_wr32
.type usb_wr32, @function
usb_wr32:
#ifdef USB_EP0_TEST
    cmp x0, #0x200
    b.lo wr32_done
    cmp x0, #0x300
    b.hs wr32_done
    sub x0, x0, #0x200
    adrp x9, g_fake_dma
    add x9, x9, :lo12:g_fake_dma
    str w1, [x9, x0]
wr32_done:
    ret
#else
    movz x9, #USB_BASE & 0xFFFF
    movk x9, #(USB_BASE >> 16) & 0xFFFF, lsl #16
    str w1, [x9, x0]
    ret
#endif

// usb_poll_csr0(w0 = mask, w1 = want_zero) -> x0 = 1 when the mask
// state matches, else 0 after EP0_POLL_MAX tries (1 us apart).
// Used for TXPKTRDY/RXPKTRDY handshake waits.
.type usb_poll_csr0, @function
usb_poll_csr0:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov w19, w0
    mov w20, w1
    mov w21, #EP0_POLL_MAX
upc_loop:
    mov x0, #REG_CSR0
    bl usb_rd16
    and w10, w0, w19
    cbz w20, upc_want_set
    cbz w10, upc_ready
    b upc_retry
upc_want_set:
    cbnz w10, upc_ready
upc_retry:
    mov x0, #1
    stp x21, xzr, [sp, #-16]!
    bl udelay
    ldp x21, xzr, [sp], #16
    subs w21, w21, #1
    b.ne upc_loop
    mov x0, #0
    b upc_done
upc_ready:
    mov x0, #1
upc_done:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_ep0_init() — device-mode bring-up (minimal, silicon-unconfirmed
// beyond the register map): INDEX=0, FADDR=0, POWER soft-connect +
// HS-enable, EP0 TX/RX interrupts + USB reset/connect interrupts on.
.global usb_ep0_init
.type usb_ep0_init, @function
usb_ep0_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #REG_INDEX
    mov x1, #0
    bl usb_wr8
    mov x0, #REG_FADDR
    mov x1, #0
    bl usb_wr8
    mov x0, #REG_INTRTXE
    mov x1, #1
    bl usb_wr16
    mov x0, #REG_INTRRXE
    mov x1, #1
    bl usb_wr16
    mov x0, #REG_INTRUSBE
    mov x1, #0x34                        // RESET|CONNECT|DISCONNECT
    bl usb_wr8
    mov x0, #REG_POWER
    mov x1, #0x60                        // SOFTCONN|HSENAB
    bl usb_wr8
    // default line coding: 115200 8N1 (00 C2 01 00 00 00 08)
    adrp x9, g_usb_ep0_linecode
    add x9, x9, :lo12:g_usb_ep0_linecode
    movz x10, #0xC200
    movk x10, #0x0001, lsl #16
    movk x10, #0x0800, lsl #48             // 00 C2 01 00 00 00 08 (LE)
    str x10, [x9]
    ldp x29, x30, [sp], #16
    ret

// usb_ep0_tx_data(x0 = src, x1 = total_len, w2 = host_len)
// IN data stage: send min(total, host_len) bytes in <=64 B packets,
// DATAEND on the last (or a trailing ZLP when exactly packet-sized
// and the host asked for more). Returns x0 = 0 ok, -1 on timeout.
.type usb_ep0_tx_data, @function
usb_ep0_tx_data:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                          // src cursor base
    mov x20, x1                          // remaining total
    mov x21, x2                          // remaining host wants
    cmp x20, x21
    b.ls 1f
    mov x20, x21
1:
    cbz x20, ep0_tx_ok                 // nothing to send (wLength == 0)
ep0_tx_chunk:
    mov x22, x20
    cmp x22, #64
    b.ls 2f
    mov x22, #64
2:
    mov x10, #0
ep0_tx_byte:
    cmp x10, x22
    b.hs ep0_tx_send
    ldrb w11, [x19, x10]
    mov x0, #REG_FIFO0
    // stash byte across the call in w12 via stack-free path: use x9
    mov w12, w11
    mov x0, #REG_FIFO0
    mov x1, x12
    stp x10, x19, [sp, #-16]!
    bl usb_wr8
    ldp x10, x19, [sp], #16
    add x10, x10, #1
    b ep0_tx_byte
ep0_tx_send:
    add x19, x19, x22
    sub x20, x20, x22
    mov x0, #REG_CSR0
    mov x1, #CSR0_TXPKTRDY
    cbnz x20, 3f
    orr x1, x1, #CSR0_DATAEND          // last chunk carries DATAEND
3:
    bl usb_wr16
    mov x0, #CSR0_TXPKTRDY
    mov w1, #1
    bl usb_poll_csr0
    cbz x0, ep0_tx_fail
    cbnz x20, ep0_tx_chunk
    // All our descriptors are <64 B or non-multiples of 64, so the
    // final chunk already carried DATAEND; no ZLP case arises.
ep0_tx_ok:
    mov x0, #0
    b ep0_tx_done
ep0_tx_fail:
    mov x0, #-1
ep0_tx_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_ep0_service() -> x0 = 1 no SETUP, 0 transfer complete, -1 stall/err.
// Processes exactly one pending control transfer (poll model).
.global usb_ep0_service
.type usb_ep0_service, @function
usb_ep0_service:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    sub sp, sp, #32                      // setup pkt [sp,0..7]

    mov x0, #REG_CSR0
    bl usb_rd16
    mov x19, x0                          // csr
    tst x19, #CSR0_RXPKTRDY
    b.ne ep0_have_setup
    mov x0, #1
    b ep0_svc_done

ep0_have_setup:
    tst x19, #CSR0_SENTSTALL
    b.eq 1f
    mov x0, #REG_CSR0
    mov x1, x19
    bic x1, x1, #CSR0_SENTSTALL
    bl usb_wr16
    mov x0, #REG_CSR0
    bl usb_rd16
    mov x19, x0
1:
    tst x19, #CSR0_SETUPEND
    b.eq 2f
    mov x0, #REG_CSR0
    mov x1, #CSR0_SVDSETUPEND
    bl usb_wr16
2:
    // read 8-byte SETUP packet from FIFO0
    mov x20, #0
ep0_rd_setup:
    cmp x20, #8
    b.hs ep0_setup_done
    mov x0, #REG_FIFO0
    bl usb_rd8
    strb w0, [sp, x20]
    add x20, x20, #1
    b ep0_rd_setup
ep0_setup_done:
    // ack the setup packet
    mov x0, #REG_CSR0
    mov x1, #CSR0_SVDRXPKTRDY
    bl usb_wr16
    // wait for the hardware to drop RXPKTRDY (kernel does the same)
    mov x0, #CSR0_RXPKTRDY
    mov w1, #1
    bl usb_poll_csr0

    ldrb w21, [sp, #0]                   // bmRequestType
    ldrb w22, [sp, #1]                   // bRequest
    ldrh w23, [sp, #2]                   // wValue
    ldrh w24, [sp, #6]                   // wLength

    // ---- standard requests ----
    cmp w22, #6
    b.eq ep0_get_desc
    cmp w22, #5
    b.eq ep0_set_address
    cmp w22, #9
    b.eq ep0_set_config
    cmp w22, #8
    b.eq ep0_get_config
    cmp w22, #0
    b.eq ep0_get_status
    cmp w22, #11
    b.eq ep0_no_data_ok
    cmp w22, #10
    b.eq ep0_get_interface

    // ---- CDC class requests (interface recipient) ----
    tst w21, #0x20
    b.eq ep0_stall
    cmp w22, #0x21
    b.eq ep0_get_linecoding
    cmp w22, #0x20
    b.eq ep0_set_linecoding
    cmp w22, #0x22                     // SET_CONTROL_LINE_STATE (DTR/RTS)
    b.eq ep0_no_data_ok
    cmp w22, #0x23                     // SEND_BREAK
    b.eq ep0_no_data_ok
    b ep0_stall

ep0_get_desc:
    lsr w10, w23, #8                     // descriptor type
    and w11, w23, #0xFF                  // descriptor index
    cmp w10, #1
    b.eq ep0_desc_device
    cmp w10, #2
    b.eq ep0_desc_config
    cmp w10, #3
    b.eq ep0_desc_string
    b ep0_stall
ep0_desc_device:
    adrp x0, usb_cdc_device_desc
    add x0, x0, :lo12:usb_cdc_device_desc
    ldrb w1, [x0]
    b ep0_send_desc
ep0_desc_config:
    adrp x0, usb_cdc_config_desc
    add x0, x0, :lo12:usb_cdc_config_desc
    ldrb w1, [x0, #2]
    ldrb w2, [x0, #3]
    lsl w2, w2, #8
    add w1, w1, w2                       // wTotalLength
    b ep0_send_desc
ep0_desc_string:
    cmp w11, #0
    b.eq ep0_str_lang
    cmp w11, #1
    b.eq ep0_str_mfr
    cmp w11, #2
    b.eq ep0_str_product
    cmp w11, #3
    b.eq ep0_str_serial
    b ep0_stall
ep0_str_lang:
    adrp x0, usb_cdc_string_lang
    add x0, x0, :lo12:usb_cdc_string_lang
    b ep0_desc_len
ep0_str_mfr:
    adrp x0, usb_cdc_string_mfr
    add x0, x0, :lo12:usb_cdc_string_mfr
    b ep0_desc_len
ep0_str_product:
    adrp x0, usb_cdc_string_product
    add x0, x0, :lo12:usb_cdc_string_product
    b ep0_desc_len
ep0_str_serial:
    adrp x0, usb_cdc_string_serial
    add x0, x0, :lo12:usb_cdc_string_serial
ep0_desc_len:
    ldrb w1, [x0]
ep0_send_desc:
    mov x2, x24                          // host wLength
    bl usb_ep0_tx_data
    cbnz x0, ep0_svc_done
    b ep0_status_out

ep0_set_address:
    and w10, w23, #0x7F
    mov x0, #REG_FADDR
    mov x1, x10
    bl usb_wr8
    b ep0_status_in_zlp

ep0_set_config:
    and w10, w23, #0xFF
    adrp x9, g_usb_ep0_config
    add x9, x9, :lo12:g_usb_ep0_config
    str x10, [x9]
    b ep0_status_in_zlp

ep0_get_config:
    // 1-byte data. Reuse linecode buffer[0] as scratch is ugly; use stack.
    adrp x9, g_usb_ep0_config
    add x9, x9, :lo12:g_usb_ep0_config
    ldrb w10, [x9]
    strb w10, [sp, #16]
    add x0, sp, #16
    mov x1, #1
    mov x2, x24
    bl usb_ep0_tx_data
    cbnz x0, ep0_svc_done
    b ep0_status_out

ep0_get_status:
    strb wzr, [sp, #16]
    strb wzr, [sp, #17]
    add x0, sp, #16
    mov x1, #2
    mov x2, x24
    bl usb_ep0_tx_data
    cbnz x0, ep0_svc_done
    b ep0_status_out

ep0_get_interface:
    strb wzr, [sp, #16]
    add x0, sp, #16
    mov x1, #1
    mov x2, x24
    bl usb_ep0_tx_data
    cbnz x0, ep0_svc_done
    b ep0_status_out

ep0_get_linecoding:
    adrp x0, g_usb_ep0_linecode
    add x0, x0, :lo12:g_usb_ep0_linecode
    mov x1, #7
    mov x2, x24
    bl usb_ep0_tx_data
    cbnz x0, ep0_svc_done
    b ep0_status_out

ep0_set_linecoding:
    // OUT data stage: expect 7 bytes, then status IN.
    mov x0, #CSR0_RXPKTRDY
    mov w1, #0
    bl usb_poll_csr0
    mov x0, #REG_COUNT0
    bl usb_rd16
    mov x20, x0                          // count
    adrp x21, g_usb_ep0_linecode
    add x21, x21, :lo12:g_usb_ep0_linecode
    mov x22, #0
ep0_lc_rd:
    cmp x22, x20
    b.hs ep0_lc_done
    cmp x22, #7
    b.hs ep0_lc_done
    mov x0, #REG_FIFO0
    bl usb_rd8
    strb w0, [x21, x22]
    add x22, x22, #1
    b ep0_lc_rd
ep0_lc_done:
    mov x0, #REG_CSR0
    mov x1, #CSR0_SVDRXPKTRDY
    cmp x20, #64
    b.lo 1f
    b 2f
1:
    orr x1, x1, #CSR0_DATAEND
2:
    bl usb_wr16
    b ep0_status_in_zlp

ep0_no_data_ok:
    b ep0_status_in_zlp

ep0_status_in_zlp:
    mov x0, #REG_CSR0
    mov x1, #CSR0_TXPKTRDY
    orr x1, x1, #CSR0_DATAEND
    bl usb_wr16
    mov x0, #0
    b ep0_svc_done

ep0_status_out:
    // Poll for the host's zero-length OUT status packet, then ack it.
    mov x0, #CSR0_RXPKTRDY
    mov w1, #0
    bl usb_poll_csr0
    mov x0, #REG_CSR0
    mov x1, #CSR0_SVDRXPKTRDY
    orr x1, x1, #CSR0_DATAEND
    bl usb_wr16
    mov x0, #0
    b ep0_svc_done

ep0_stall:
    mov x0, #REG_CSR0
    mov x1, #CSR0_SENDSTALL
    bl usb_wr16
    mov x0, #-1
    b ep0_svc_done
ep0_svc_done:
    add sp, sp, #32
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

#ifdef USB_EP0_TEST
// usb_fake_seed_setup(w0=bmReqType, w1=bRequest, w2=wValue,
//                     w3=wIndex, w4=wLength)
// Loads the fake RX FIFO with a SETUP packet and raises RXPKTRDY |
// SETUPEND in the fake CSR0, as hardware would after a SETUP token.
.global usb_fake_seed_setup
.type usb_fake_seed_setup, @function
usb_fake_seed_setup:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    sub sp, sp, #32
    strb w0, [sp, #0]
    strb w1, [sp, #1]
    strh w2, [sp, #2]
    strh w3, [sp, #4]
    strh w4, [sp, #6]
    adrp x19, g_usb_fake_rxbuf
    add x19, x19, :lo12:g_usb_fake_rxbuf
    mov x20, #0
1:
    cmp x20, #8
    b.hs 2f
    ldrb w10, [sp, x20]
    strb w10, [x19, x20]
    add x20, x20, #1
    b 1b
2:
    adrp x9, g_usb_fake_rx_len
    add x9, x9, :lo12:g_usb_fake_rx_len
    mov x10, #8
    str x10, [x9]
    adrp x9, g_usb_fake_rx_pos
    add x9, x9, :lo12:g_usb_fake_rx_pos
    str xzr, [x9]
    adrp x9, g_usb_fake_tx_pos
    add x9, x9, :lo12:g_usb_fake_tx_pos
    str xzr, [x9]
    adrp x9, g_usb_fake_pktlen
    add x9, x9, :lo12:g_usb_fake_pktlen
    str xzr, [x9]
    adrp x9, g_usb_fake_csr0
    add x9, x9, :lo12:g_usb_fake_csr0
    mov w10, #(CSR0_RXPKTRDY | CSR0_SETUPEND)
    strh w10, [x9]
    add sp, sp, #32
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_fake_seed_bulk_rx(x0 = ep, x1 = src, x2 = len)
// Copies src into the bulk RX buffer for ep, sets RXCOUNT=len and
// RXPKTRDY in the fake RXCSR cell, as hardware would on packet RX.
.global usb_fake_seed_bulk_rx
.type usb_fake_seed_bulk_rx, @function
usb_fake_seed_bulk_rx:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                        // ep
    mov x20, x1                        // src
    mov x21, x2                        // len
    adrp x22, g_fake_brx
    add x22, x22, :lo12:g_fake_brx
    lsl x9, x19, #6
    add x22, x22, x9
    mov x9, #0
1:
    cmp x9, x21
    b.hs 2f
    ldrb w10, [x20, x9]
    strb w10, [x22, x9]
    add x9, x9, #1
    b 1b
2:
    adrp x9, g_fake_brx_len
    add x9, x9, :lo12:g_fake_brx_len
    str x21, [x9, x19, lsl #3]
    adrp x9, g_fake_brx_pos
    add x9, x9, :lo12:g_fake_brx_pos
    str xzr, [x9, x19, lsl #3]
    adrp x9, g_fake_idx16
    add x9, x9, :lo12:g_fake_idx16
    lsl x10, x19, #4
    add x9, x9, x10
    strh w21, [x9, #8]                 // RXCOUNT cell 4
    ldrh w10, [x9, #6]                 // RXCSR cell 3
    orr w10, w10, #1                   // RXPKTRDY
    strh w10, [x9, #6]
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_fake_bulk_tx_len(x0 = ep) -> x0 = completed packet length
.global usb_fake_bulk_tx_len
.type usb_fake_bulk_tx_len, @function
usb_fake_bulk_tx_len:
    adrp x9, g_fake_bpktlen
    add x9, x9, :lo12:g_fake_bpktlen
    ldr x0, [x9, x0, lsl #3]
    ret

// usb_fake_bulk_tx_ptr(x0 = ep) -> x0 = completed packet buffer ptr
.global usb_fake_bulk_tx_ptr
.type usb_fake_bulk_tx_ptr, @function
usb_fake_bulk_tx_ptr:
    mov x9, x0
    adrp x0, g_fake_bpkt
    add x0, x0, :lo12:g_fake_bpkt
    lsl x9, x9, #6
    add x0, x0, x9
    ret

// usb_fake_set_intr(w0 = txmask, w1 = rxmask, w2 = usbbits)
// Seeds INTRTX/INTRRX cells and the INTRUSB byte for IRQ tests.
.global usb_fake_set_intr
.type usb_fake_set_intr, @function
usb_fake_set_intr:
    adrp x9, g_fake_intr
    add x9, x9, :lo12:g_fake_intr
    strh w0, [x9, #0]
    strh w1, [x9, #2]
    adrp x9, g_usb_fake_regs
    add x9, x9, :lo12:g_usb_fake_regs
    strb w2, [x9, #0x0A]
    ret

// usb_ep0_selftest() -> x0 = 0 pass, -1 fail. Prints one line per case.
.global usb_ep0_selftest
.type usb_ep0_selftest, @function
usb_ep0_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    bl usb_ep0_init

    // Case 1: GET_DESCRIPTOR(DEVICE, len=18)
    adr x0, msg_ut1
    bl uart_puts
    mov w0, #0x80
    mov w1, #6
    mov w2, #0x0100
    mov w3, #0
    mov w4, #18
    bl usb_fake_seed_setup
    bl usb_ep0_service
    cbnz x0, ut_fail
    adrp x9, g_usb_fake_pktlen
    add x9, x9, :lo12:g_usb_fake_pktlen
    ldr x10, [x9]
    cmp x10, #18
    b.ne ut_fail
    adrp x9, g_usb_fake_pkt
    add x9, x9, :lo12:g_usb_fake_pkt
    ldrb w10, [x9]
    cmp w10, #18
    b.ne ut_fail
    ldrb w10, [x9, #1]
    cmp w10, #1
    b.ne ut_fail
    adr x0, msg_ut_ok
    bl uart_puts

    // Case 2: GET_DESCRIPTOR(CONFIG, len=9)
    adr x0, msg_ut2
    bl uart_puts
    mov w0, #0x80
    mov w1, #6
    mov w2, #0x0200
    mov w3, #0
    mov w4, #9
    bl usb_fake_seed_setup
    bl usb_ep0_service
    cbnz x0, ut_fail
    adrp x9, g_usb_fake_pktlen
    add x9, x9, :lo12:g_usb_fake_pktlen
    ldr x10, [x9]
    cmp x10, #9
    b.ne ut_fail
    adrp x9, g_usb_fake_pkt
    add x9, x9, :lo12:g_usb_fake_pkt
    ldrb w10, [x9, #1]
    cmp w10, #2
    b.ne ut_fail
    adr x0, msg_ut_ok
    bl uart_puts

    // Case 3: SET_ADDRESS 5 -> FADDR reg == 5
    adr x0, msg_ut3
    bl uart_puts
    mov w0, #0x00
    mov w1, #5
    mov w2, #5
    mov w3, #0
    mov w4, #0
    bl usb_fake_seed_setup
    bl usb_ep0_service
    cbnz x0, ut_fail
    adrp x9, g_usb_fake_regs
    add x9, x9, :lo12:g_usb_fake_regs
    ldrb w10, [x9, #REG_FADDR]
    cmp w10, #5
    b.ne ut_fail
    adr x0, msg_ut_ok
    bl uart_puts

    // Case 4: unknown request stalls
    adr x0, msg_ut4
    bl uart_puts
    mov w0, #0x80
    mov w1, #0xFF
    mov w2, #0
    mov w3, #0
    mov w4, #0
    bl usb_fake_seed_setup
    bl usb_ep0_service
    cmp x0, #-1
    b.ne ut_fail
    adrp x9, g_usb_fake_csr0
    add x9, x9, :lo12:g_usb_fake_csr0
    ldrh w10, [x9]
    tst w10, #CSR0_SENDSTALL
    b.eq ut_fail
    adr x0, msg_ut_ok
    bl uart_puts

    // Case 5: CDC GET_LINE_CODING -> 7 bytes, rate 115200 (0x0001C200)
    adr x0, msg_ut5
    bl uart_puts
    mov w0, #0xA1
    mov w1, #0x21
    mov w2, #0
    mov w3, #0
    mov w4, #7
    bl usb_fake_seed_setup
    bl usb_ep0_service
    cbnz x0, ut_fail
    adrp x9, g_usb_fake_pktlen
    add x9, x9, :lo12:g_usb_fake_pktlen
    ldr x10, [x9]
    cmp x10, #7
    b.ne ut_fail
    adrp x9, g_usb_fake_pkt
    add x9, x9, :lo12:g_usb_fake_pkt
    ldrb w10, [x9, #1]
    cmp w10, #0xC2
    b.ne ut_fail
    ldrb w10, [x9, #2]
    cmp w10, #0x01
    b.ne ut_fail
    adr x0, msg_ut_ok
    bl uart_puts

    mov x0, #0
    b ut_ret
ut_fail:
    adr x0, msg_ut_fail
    bl uart_puts
    mov x0, #-1
ut_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#endif // USB_EP0_TEST

.section .rodata
msg_ut1: .asciz "usbtest: getdesc-device ..."
msg_ut2: .asciz "usbtest: getdesc-config ..."
msg_ut3: .asciz "usbtest: set-address ..."
msg_ut4: .asciz "usbtest: unknown-stall ..."
msg_ut5: .asciz "usbtest: get-line-coding ..."
msg_ut_ok:   .asciz " ok\r\n"
msg_ut_fail: .asciz " FAIL\r\n"

