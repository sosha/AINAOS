// hal/usb_endpoints.S — MUSB HDRC bulk/interrupt endpoints + SPI 73
// IRQ handler (#58 Phase 3).
//
// Endpoint programming mirrors the MTK BSP gadget enable path
// (musb_gadget.c: musb_gadget_enable + fifo_setup):
//   - INDEX-select the endpoint, program TXMAXP/RXMAXP = max packet
//   - IN eps: TXCSR = MODE|CLRDATATOG (+FLUSHFIFO if FIFONOTEMPTY),
//     written twice (double-buffer settle, kernel does the same)
//   - dynamic FIFO sizing: TXFIFOSZ/RXFIFOSZ = log2(maxp)-3,
//     TXFIFOADD/RXFIFOADD = fifo_addr>>3 (single-buffer map below)
//   - INTRTXE/INTRRXE enable bits per endpoint
// Static FIFO RAM map (dynamic sizing must tile the dual-port RAM in
// enable order): EP0 64 @0 (fixed, not programmed here), EP1 TX 16
// @64, EP2 RX 64 @80, EP3 TX 64 @144.
//
// Data plane is PIO/poll (no DMA): usb_ep_in chunks to maxp with
// TXPKTRDY (+AUTOSET while more remains, as in musb_g_tx);
// usb_ep_out reads RXCOUNT bytes then acks RXPKTRDY.
//
// IRQ model matches kernel/irq/irq.S: the dispatcher compares the
// INTID against g_usb_irq (0 = disabled) and calls usb_irq_handler,
// which records pending TX/RX endpoint bits + INTRUSB events and
// write-back-clears the MUSB interrupt registers (kernel semantics).
//
// Register access reuses usb_rd8/wr8/rd16/wr16 from hal/usb_ep0.S, so
// USB_EP0_TEST builds run this code against the fake HDRC regfile
// (per-ep indexed cells + FIFO capture) exactly like EP0.

.equ REG_INTRTX,   0x02
.equ REG_INTRRX,   0x04
.equ REG_INTRTXE,  0x06
.equ REG_INTRRXE,  0x08
.equ REG_INTRUSB,  0x0A
.equ REG_INTRUSBE, 0x0B
.equ REG_INDEX,    0x0E
.equ REG_TXMAXP,   0x10
.equ REG_TXCSR,    0x12
.equ REG_RXMAXP,   0x14
.equ REG_RXCSR,    0x16
.equ REG_RXCOUNT,  0x18
.equ REG_FIFO0,    0x20
.equ REG_TXFIFOSZ, 0x62
.equ REG_RXFIFOSZ, 0x63
.equ REG_TXFIFOADD,0x64
.equ REG_RXFIFOADD,0x66

.equ TXCSR_AUTOSET,     0x8000
.equ TXCSR_MODE,        0x2000
.equ TXCSR_CLRDATATOG,  0x0040
.equ TXCSR_FLUSHFIFO,   0x0008
.equ TXCSR_FIFONOTEMPTY,0x0002
.equ TXCSR_TXPKTRDY,    0x0001

.equ RXCSR_CLRDATATOG,  0x0080
.equ RXCSR_FLUSHFIFO,   0x0010
.equ RXCSR_RXPKTRDY,    0x0001

.equ USB_SPI,           73
.equ USB_INTID,         (32 + 73)
.equ EP_POLL_MAX,       10000

.section .bss
.balign 8
.global g_usb_irq
g_usb_irq:        .skip 8              // INTID for SPI 73, 0 = disabled
.global g_usb_pending_tx
g_usb_pending_tx: .skip 8              // INTRTX bits awaiting service
.global g_usb_pending_rx
g_usb_pending_rx: .skip 8              // INTRRX bits awaiting service
.global g_usb_event_usb
g_usb_event_usb:  .skip 8              // accumulated INTRUSB bits
.global g_usb_ep_maxp
g_usb_ep_maxp:    .skip 32             // max packet per ep (4 x 8B)

.section .text
.align 4

// usb_ep_select(x0 = ep) — INDEX = ep. Tail into usb_wr8.
.global usb_ep_select
.type usb_ep_select, @function
usb_ep_select:
    mov x1, x0
    mov x0, #REG_INDEX
    b usb_wr8

// usb_poll16(x0 = off, w1 = mask, w2 = want_zero) -> x0 = 1 ok, 0 timeout.
// INDEX must already select the endpoint. Bounded (EP_POLL_MAX x 1us).
.type usb_poll16, @function
usb_poll16:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov w20, w1
    mov w21, w2
    mov w22, #EP_POLL_MAX
up16_loop:
    mov x0, x19
    bl usb_rd16
    and w10, w0, w20
    cbz w21, up16_want_set
    cbz w10, up16_ready
    b up16_retry
up16_want_set:
    cbnz w10, up16_ready
up16_retry:
    mov x0, #1
    stp x22, xzr, [sp, #-16]!
    bl udelay
    ldp x22, xzr, [sp], #16
    subs w22, w22, #1
    b.ne up16_loop
    mov x0, #0
    b up16_done
up16_ready:
    mov x0, #1
up16_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_endpoints_init() — program EP1 (IN interrupt, 16 B), EP2 (OUT
// bulk, 64 B), EP3 (IN bulk, 64 B) per the map in the file header.
.global usb_endpoints_init
.type usb_endpoints_init, @function
usb_endpoints_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    // maxp table: ep1=16, ep2=64, ep3=64
    adrp x19, g_usb_ep_maxp
    add x19, x19, :lo12:g_usb_ep_maxp
    mov x20, #16
    str x20, [x19, #8]
    mov x20, #64
    str x20, [x19, #16]
    str x20, [x19, #24]

    // ---- EP1: IN interrupt, 16 B, FIFO @64 (add 8, size code 1) ----
    mov x0, #1
    bl usb_ep_select
    mov x0, #REG_TXMAXP
    mov x1, #16
    bl usb_wr16
    mov x0, #REG_TXCSR
    bl usb_rd16
    mov x20, x0
    mov x0, #TXCSR_MODE
    orr x0, x0, #TXCSR_CLRDATATOG
    tst w20, #TXCSR_FIFONOTEMPTY
    b.eq 1f
    orr x0, x0, #TXCSR_FLUSHFIFO
1:
    mov x19, x0                        // deferred: x19 reused below, use stack-free reg x20 swapped
    mov x0, #REG_TXCSR
    mov x1, x19
    bl usb_wr16
    mov x0, #REG_TXCSR
    mov x1, x19
    bl usb_wr16
    mov x0, #REG_TXFIFOSZ
    mov x1, #1
    bl usb_wr8
    mov x0, #REG_TXFIFOADD
    mov x1, #8
    bl usb_wr16

    // ---- EP2: OUT bulk, 64 B, FIFO @80 (add 10, size code 3) ----
    mov x0, #2
    bl usb_ep_select
    mov x0, #REG_RXMAXP
    mov x1, #64
    bl usb_wr16
    mov x0, #REG_RXFIFOSZ
    mov x1, #3
    bl usb_wr8
    mov x0, #REG_RXFIFOADD
    mov x1, #10
    bl usb_wr16

    // ---- EP3: IN bulk, 64 B, FIFO @144 (add 18, size code 3) ----
    mov x0, #3
    bl usb_ep_select
    mov x0, #REG_TXMAXP
    mov x1, #64
    bl usb_wr16
    mov x0, #REG_TXCSR
    bl usb_rd16
    mov x20, x0
    mov x0, #TXCSR_MODE
    orr x0, x0, #TXCSR_CLRDATATOG
    tst w20, #TXCSR_FIFONOTEMPTY
    b.eq 2f
    orr x0, x0, #TXCSR_FLUSHFIFO
2:
    mov x19, x0
    mov x0, #REG_TXCSR
    mov x1, x19
    bl usb_wr16
    mov x0, #REG_TXCSR
    mov x1, x19
    bl usb_wr16
    mov x0, #REG_TXFIFOSZ
    mov x1, #3
    bl usb_wr8
    mov x0, #REG_TXFIFOADD
    mov x1, #18
    bl usb_wr16

    // ---- interrupt enables: INTRTXE |= ep1|ep3, INTRRXE |= ep2 ----
    mov x0, #REG_INTRTXE
    bl usb_rd16
    mov x11, #0xA                      // bits 1 and 3 (not a logical imm)
    orr w0, w0, w11
    mov x1, x0
    mov x0, #REG_INTRTXE
    bl usb_wr16
    mov x0, #REG_INTRRXE
    bl usb_rd16
    orr x0, x0, #0x4                   // bit 2
    mov x1, x0
    mov x0, #REG_INTRRXE
    bl usb_wr16
    mov x0, #REG_INTRUSBE
    bl usb_rd8
    mov x11, #0x34                     // RESET|CONNECT|DISCONNECT
    orr w0, w0, w11
    mov x1, x0
    mov x0, #REG_INTRUSBE
    bl usb_wr8

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_ep_in(x0 = ep, x1 = buf, x2 = len) -> x0 = 0 ok, -1 timeout.
// Sends len bytes in <=maxp packets (AUTOSET while more remains);
// len == 0 sends one zero-length packet.
.global usb_ep_in
.type usb_ep_in, @function
usb_ep_in:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                        // ep
    and x19, x19, #3                   // ep in 0..3 (EP0 handled separately)
    mov x20, x1                        // buf cursor
    mov x21, x2                        // remaining
    mov x0, x19
    bl usb_ep_select
    adrp x9, g_usb_ep_maxp
    add x9, x9, :lo12:g_usb_ep_maxp
    ldr x22, [x9, x19, lsl #3]         // maxp
    cbnz x22, 1f
    mov x22, #64
1:
    cbnz x21, epin_chunk
    // zero-length packet
    mov x0, #REG_TXCSR
    mov w1, #TXCSR_TXPKTRDY
    mov w2, #1
    bl usb_poll16
    cbz x0, epin_fail
    mov x0, #REG_TXCSR
    bl usb_rd16
    orr x0, x0, #TXCSR_TXPKTRDY
    mov x1, x0
    mov x0, #REG_TXCSR
    bl usb_wr16
    b epin_ok
epin_chunk:
    mov x23, x22                       // chunk = min(remaining, maxp)
    cmp x23, x21
    b.ls 2f
    mov x23, x21
2:
    mov x0, #REG_TXCSR
    mov w1, #TXCSR_TXPKTRDY
    mov w2, #1
    bl usb_poll16
    cbz x0, epin_fail
    mov x24, #0                        // i
epin_wr_byte:
    cmp x24, x23
    b.hs epin_send
    ldrb w10, [x20, x24]
    mov x0, #REG_FIFO0
    lsl x11, x19, #2
    add x0, x0, x11
    mov x1, x10
    bl usb_wr8
    add x24, x24, #1
    b epin_wr_byte
epin_send:
    add x20, x20, x23
    sub x21, x21, x23
    mov x0, #REG_TXCSR
    bl usb_rd16
    orr x0, x0, #TXCSR_TXPKTRDY
    cbz x21, 3f
    orr x0, x0, #TXCSR_AUTOSET
3:
    mov x1, x0
    mov x0, #REG_TXCSR
    bl usb_wr16
    cbnz x21, epin_chunk
epin_ok:
    mov x0, #0
    b epin_done
epin_fail:
    mov x0, #-1
epin_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_ep_out(x0 = ep, x1 = buf, x2 = maxlen) -> x0 = bytes received
// (>= 0) or -1 on timeout. Reads one packet (RXCOUNT bytes, capped
// at maxlen), then acks RXPKTRDY.
.global usb_ep_out
.type usb_ep_out, @function
usb_ep_out:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, xzr, [sp, #-16]!          // x23 = i (rd8 clobbers x9-x13)
    mov x19, x0                        // ep
    mov x20, x1                        // buf
    mov x21, x2                        // maxlen
    mov x0, x19
    bl usb_ep_select
    mov x0, #REG_RXCSR
    mov w1, #RXCSR_RXPKTRDY
    mov w2, #0
    bl usb_poll16
    cbz x0, epout_fail
    mov x0, #REG_RXCOUNT
    bl usb_rd16
    mov x22, x0                        // count
    cmp x22, x21
    b.ls 1f
    mov x22, x21
1:
    mov x23, #0                        // i
epout_rd_byte:
    cmp x23, x22
    b.hs epout_ack
    mov x0, #REG_FIFO0
    lsl x10, x19, #2
    add x0, x0, x10
    bl usb_rd8
    strb w0, [x20, x23]
    add x23, x23, #1
    b epout_rd_byte
epout_ack:
    mov x0, #REG_RXCSR
    bl usb_rd16
    orr x0, x0, #RXCSR_RXPKTRDY
    mov x1, x0
    mov x0, #REG_RXCSR
    bl usb_wr16
    mov x0, x22
    b epout_done
epout_fail:
    mov x0, #-1
epout_done:
    ldp x23, xzr, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_irq_handler() — MUSB interrupt service (called by the IRQ
// dispatcher with IRQs masked; leaf-ish, MMIO only). Records and
// clears INTRUSB/INTRTX/INTRRX via write-back acknowledge.
.global usb_irq_handler
.type usb_irq_handler, @function
usb_irq_handler:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x0, #REG_INTRUSB
    bl usb_rd8
    mov x19, x0
    mov w20, #0x34                    // INTRUSBE (RESET|CONNECT|DISCONNECT);
    and x19, x19, x20                 // 0x34 is not an encodable and-immediate
    cbz x19, usbh_notx
    adrp x9, g_usb_event_usb
    add x9, x9, :lo12:g_usb_event_usb
    ldr x20, [x9]
    orr x20, x20, x19
    str x20, [x9]
    mov x0, #REG_INTRUSB
    mov x1, x19
    bl usb_wr8
usbh_notx:
    mov x0, #REG_INTRTX
    bl usb_rd16
    mov x19, x0
    mov w20, #0xA                     // INTRTXE (ep1|ep3)
    and x19, x19, x20
    cbz x19, usbh_notrx
    adrp x9, g_usb_pending_tx
    add x9, x9, :lo12:g_usb_pending_tx
    ldr x20, [x9]
    orr x20, x20, x19
    str x20, [x9]
    mov x0, #REG_INTRTX
    mov x1, x19
    bl usb_wr16
usbh_notrx:
    mov x0, #REG_INTRRX
    bl usb_rd16
    mov x19, x0
    and x19, x19, #0x4               // mask with INTRRXE (ep2)
    cbz x19, usbh_done
    adrp x9, g_usb_pending_rx
    add x9, x9, :lo12:g_usb_pending_rx
    ldr x20, [x9]
    orr x20, x20, x19
    str x20, [x9]
    mov x0, #REG_INTRRX
    mov x1, x19
    bl usb_wr16
usbh_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// usb_irq_init() — publish the SPI 73 INTID for the dispatcher and
// route it through the GIC (MT6795 only; QEMU has no USB device, and
// the handler is exercised directly by the selftest there).
.global usb_irq_init
.type usb_irq_init, @function
usb_irq_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
#ifdef PLATFORM_MT6795
    adrp x9, g_usb_irq
    add x9, x9, :lo12:g_usb_irq
    mov x10, #USB_INTID
    str x10, [x9]
    mov x0, #USB_INTID
    mov x1, #0x40
    bl gic_route
#endif
    ldp x29, x30, [sp], #16
    ret

#ifdef USB_EP0_TEST
// usb_endpoints_selftest() -> x0 = 0 pass, -1 fail.
.global usb_endpoints_selftest
.type usb_endpoints_selftest, @function
usb_endpoints_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #64                    // [sp]=out dst, [sp+32]=src

    // src buffers: "HELLO" at sp+32, "DATA" at sp+48 (LE words)
    movz x10, #0x4548
    movk x10, #0x4C4C, lsl #16
    movk x10, #0x004F, lsl #32
    str x10, [sp, #32]
    movz x10, #0x4144
    movk x10, #0x4154, lsl #16
    str x10, [sp, #48]

    // Case 1: endpoint programming
    adr x0, msg_be1
    bl uart_puts
    bl usb_endpoints_init
    mov x0, #1
    bl usb_ep_select
    mov x0, #REG_TXMAXP
    bl usb_rd16
    cmp x0, #16
    b.ne be_fail
    mov x0, #REG_TXCSR
    bl usb_rd16
    mov x11, #0x2040
    and w0, w0, w11
    cmp w0, w11
    b.ne be_fail
    mov x0, #3
    bl usb_ep_select
    mov x0, #REG_TXMAXP
    bl usb_rd16
    cmp x0, #64
    b.ne be_fail
    mov x0, #2
    bl usb_ep_select
    mov x0, #REG_RXMAXP
    bl usb_rd16
    cmp x0, #64
    b.ne be_fail
    mov x0, #REG_TXFIFOSZ
    bl usb_rd8
    and x0, x0, #0xF
    cmp x0, #3
    b.ne be_fail
    mov x0, #REG_TXFIFOADD
    bl usb_rd16
    cmp x0, #18
    b.ne be_fail
    mov x0, #REG_RXFIFOSZ
    bl usb_rd8
    and x0, x0, #0xF
    cmp x0, #3
    b.ne be_fail
    mov x0, #REG_RXFIFOADD
    bl usb_rd16
    cmp x0, #10
    b.ne be_fail
    adr x0, msg_be_ok
    bl uart_puts

    // Case 2: EP3 bulk IN "HELLO"
    adr x0, msg_be2
    bl uart_puts
    mov x0, #3
    add x1, sp, #32
    mov x2, #5
    bl usb_ep_in
    cbnz x0, be_fail
    mov x0, #3
    bl usb_fake_bulk_tx_len
    cmp x0, #5
    b.ne be_fail
    mov x0, #3
    bl usb_fake_bulk_tx_ptr
    ldrb w10, [x0]
    cmp w10, #0x48
    b.ne be_fail
    ldrb w10, [x0, #4]
    cmp w10, #0x4F
    b.ne be_fail
    adr x0, msg_be_ok
    bl uart_puts

    // Case 3: EP2 bulk OUT "DATA"
    adr x0, msg_be3
    bl uart_puts
    mov x0, #2
    add x1, sp, #48
    mov x2, #4
    bl usb_fake_seed_bulk_rx
    mov x0, #2
    mov x1, sp
    mov x2, #64
    bl usb_ep_out
    cmp x0, #4
    b.ne be_fail
    ldrb w10, [sp]
    cmp w10, #0x44
    b.ne be_fail
    ldrb w10, [sp, #3]
    cmp w10, #0x41
    b.ne be_fail
    adr x0, msg_be_ok
    bl uart_puts

    // Case 4: EP1 interrupt IN (3 bytes)
    adr x0, msg_be4
    bl uart_puts
    mov x0, #1
    add x1, sp, #32
    mov x2, #3
    bl usb_ep_in
    cbnz x0, be_fail
    mov x0, #1
    bl usb_fake_bulk_tx_len
    cmp x0, #3
    b.ne be_fail
    adr x0, msg_be_ok
    bl uart_puts

    // Case 5: IRQ handler records + clears
    adr x0, msg_be5
    bl uart_puts
    mov w0, #0x09                      // INTRTX: ep0|ep3
    mov w1, #0x04                      // INTRRX: ep2
    mov w2, #0x14                      // INTRUSB: RESET|CONNECT
    bl usb_fake_set_intr
    bl usb_irq_handler
    adrp x9, g_usb_pending_tx
    add x9, x9, :lo12:g_usb_pending_tx
    ldr x10, [x9]
    mov x11, #0x09
    and w10, w10, w11
    cmp w10, #0x09
    b.ne be_fail
    adrp x9, g_usb_pending_rx
    add x9, x9, :lo12:g_usb_pending_rx
    ldr x10, [x9]
    and x10, x10, #0x04
    cmp x10, #0x04
    b.ne be_fail
    adrp x9, g_usb_event_usb
    add x9, x9, :lo12:g_usb_event_usb
    ldr x10, [x9]
    mov x11, #0x14
    and w10, w10, w11
    cmp w10, #0x14
    b.ne be_fail
    mov x0, #REG_INTRTX
    bl usb_rd16
    cbnz x0, be_fail
    mov x0, #REG_INTRUSB
    bl usb_rd8
    cbnz x0, be_fail
    adr x0, msg_be_ok
    bl uart_puts

    mov x0, #0
    b be_ret
be_fail:
    adr x0, msg_be_fail
    bl uart_puts
    mov x0, #-1
be_ret:
    add sp, sp, #64
    ldp x29, x30, [sp], #16
    ret
#endif // USB_EP0_TEST

.section .rodata
msg_be1: .asciz "usbtest: bulk-init ..."
msg_be2: .asciz "usbtest: bulk-in ..."
msg_be3: .asciz "usbtest: bulk-out ..."
msg_be4: .asciz "usbtest: int-in ..."
msg_be5: .asciz "usbtest: irq-handler ..."

msg_be_ok:   .asciz " ok\r\n"
msg_be_fail: .asciz " FAIL\r\n"
