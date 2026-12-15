// hal/usb_cdc.S — CDC-ACM data plane: EP0 pump + bulk<->shell bridge (#58).
//
// usb_cdc_service() is called from the shell readline idle loop
// (kernel/shell/shell.S). It is a no-op until usb_cdc_init() runs
// (usb_boot_init on MT6795, platform_init after SPI 73 routing):
//   1. INTRUSB RESET|DISCONNECT events (latched by usb_irq_handler
//      into g_usb_event_usb) deconfigure EP0, flush the TX ring, and
//      on RESET reprogram the bulk endpoints — the host re-enumerates
//      from scratch, so reconnect needs no reboot (INTRUSB bits per
//      stock musb_regs.h: RESET 0x04, CONNECT 0x10, DISCONNECT 0x20).
//   2. EP0 control pump: INDEX=0 then usb_ep0_service() (bounded
//      repeats). INDEX must be re-selected every time: bulk ops
//      leave INDEX on their endpoint and CSR0 is the indexed reg.
//   3. Bulk gate: nothing moves until SET_CONFIGURATION lands
//      (g_usb_ep0_config != 0) — before that the host cannot legally
//      send bulk data and EP3 has no reader.
//   4. RX: EP2 RXPKTRDY pre-checked in RXCSR (usb_ep_out would block
//      ~10 ms polling it every call), then usb_ep_out bytes are
//      pushed into the shell UART RX ring (uart_rx_push), so the
//      readline sees USB input exactly like UART input.
//   5. TX: bytes queued by usb_cdc_tx_push() (teed from uart_putc
//      when enabled) are drained one <=64 B packet at a time via
//      EP3 usb_ep_in, pre-checked against TXPKTRDY==0. The ring tail
//      only advances on a successful send; on timeout the packet is
//      retried next service call.
//
// INTRUSB bit values: RESET 0x04 | DISCONNECT 0x20 (stock musb_regs.h).

.equ CDC_REG_INDEX,   0x0E
.equ CDC_REG_TXCSR,   0x12
.equ CDC_REG_RXCSR,   0x16
.equ CDC_TX_RING_MASK, 0x7FF          // 2048-byte TX ring

.equ INTRUSB_RESET,      0x04
.equ INTRUSB_DISCONNECT, 0x20

.section .bss
.balign 8
.global g_usb_cdc_enabled
g_usb_cdc_enabled:  .skip 8           // 1 after usb_cdc_init
.global g_usb_cdc_tx_head
g_usb_cdc_tx_head:  .skip 8           // producer index (uart_putc tee)
.global g_usb_cdc_tx_tail
g_usb_cdc_tx_tail:  .skip 8           // consumer index (usb_cdc_service)
cdc_tx_buf:         .skip 2048
cdc_rx_buf:         .skip 64
cdc_tx_pkt:         .skip 64

.section .text
.align 4

// usb_cdc_init() — enable the CDC data plane, empty the TX ring.
.global usb_cdc_init
.type usb_cdc_init, @function
usb_cdc_init:
    adrp x9, g_usb_cdc_tx_head
    add x9, x9, :lo12:g_usb_cdc_tx_head
    str xzr, [x9]
    adrp x9, g_usb_cdc_tx_tail
    add x9, x9, :lo12:g_usb_cdc_tx_tail
    str xzr, [x9]
    adrp x9, g_usb_cdc_enabled
    add x9, x9, :lo12:g_usb_cdc_enabled
    mov x10, #1
    str x10, [x9]
    ret

// usb_cdc_tx_push(w1 = byte) — queue one TX byte (dropped when the
// ring is full or CDC is disabled). Leaf: clobbers x9-x14 only and
// preserves w1, so uart_putc can call it inline at its done label.
.global usb_cdc_tx_push
.type usb_cdc_tx_push, @function
usb_cdc_tx_push:
    adrp x9, g_usb_cdc_enabled
    add x9, x9, :lo12:g_usb_cdc_enabled
    ldr x9, [x9]
    cbz x9, 1f
    adrp x9, g_usb_cdc_tx_head
    add x9, x9, :lo12:g_usb_cdc_tx_head
    ldr x10, [x9]                     // head
    adrp x11, g_usb_cdc_tx_tail
    add x11, x11, :lo12:g_usb_cdc_tx_tail
    ldr x11, [x11]                    // tail
    add x12, x10, #1
    and x12, x12, #CDC_TX_RING_MASK
    cmp x12, x11
    b.eq 1f                           // full: drop
    adrp x13, cdc_tx_buf
    add x13, x13, :lo12:cdc_tx_buf
    and x14, x10, #CDC_TX_RING_MASK
    strb w1, [x13, x14]
    dmb ish                           // publish data before the head
    str x12, [x9]
1:
    ret

// usb_cdc_service() -> x0 = 0 always (best-effort pump).
.global usb_cdc_service
.type usb_cdc_service, @function
usb_cdc_service:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    adrp x9, g_usb_cdc_enabled
    add x9, x9, :lo12:g_usb_cdc_enabled
    ldr x9, [x9]
    cbz x9, cdc_done

    // ---- bus reset / disconnect handling ------------------------------
    adrp x9, g_usb_event_usb
    add x9, x9, :lo12:g_usb_event_usb
    ldr x19, [x9]                     // latched INTRUSB events
    mov w20, #(INTRUSB_RESET | INTRUSB_DISCONNECT)
    and w20, w20, w19
    cbz w20, cdc_ep0_pump
    bic x19, x19, x20
    str x19, [x9]                     // clear handled bits
    adrp x9, g_usb_ep0_config
    add x9, x9, :lo12:g_usb_ep0_config
    str xzr, [x9]                     // deconfigured until host re-enumerates
    adrp x9, g_usb_cdc_tx_head
    add x9, x9, :lo12:g_usb_cdc_tx_head
    ldr x10, [x9]
    adrp x9, g_usb_cdc_tx_tail
    add x9, x9, :lo12:g_usb_cdc_tx_tail
    str x10, [x9]                     // flush TX ring
    tst w20, #INTRUSB_RESET
    b.eq cdc_ep0_pump
    bl usb_endpoints_init             // RESET: restore FIFO/toggle state

    // ---- EP0 control pump (bounded) -----------------------------------
cdc_ep0_pump:
    mov w20, #0
1:
    mov x0, #0
    bl usb_ep_select
    bl usb_ep0_service
    cbnz x0, 2f                       // 1 = idle, -1 = stalled: stop
    add w20, w20, #1
    cmp w20, #4
    b.lo 1b
2:
    // ---- bulk gate: host must have SET_CONFIGURATION -------------------
    adrp x9, g_usb_ep0_config
    add x9, x9, :lo12:g_usb_ep0_config
    ldr x9, [x9]
    cbz x9, cdc_done

    // ---- RX: EP2 bulk OUT -> shell UART RX ring ------------------------
    mov x0, #2
    bl usb_ep_select
    mov x0, #CDC_REG_RXCSR
    bl usb_rd16
    tst w0, #1                        // RXCSR_RXPKTRDY
    b.eq cdc_tx_path
    mov x0, #2
    adrp x1, cdc_rx_buf
    add x1, x1, :lo12:cdc_rx_buf
    mov x2, #64
    bl usb_ep_out
    cmp x0, #0
    b.lt cdc_tx_path
    mov x22, x0                       // byte count
    mov x21, #0                       // i
cdc_rx_loop:
    cmp x21, x22
    b.hs cdc_tx_path
    adrp x9, cdc_rx_buf
    add x9, x9, :lo12:cdc_rx_buf
    ldrb w10, [x9, x21]
    mov w0, w10
    bl uart_rx_push
    add x21, x21, #1
    b cdc_rx_loop

    // ---- TX: ring -> EP3 bulk IN ---------------------------------------
cdc_tx_path:
    adrp x9, g_usb_cdc_tx_head
    add x9, x9, :lo12:g_usb_cdc_tx_head
    ldr x10, [x9]                     // head
    adrp x9, g_usb_cdc_tx_tail
    add x9, x9, :lo12:g_usb_cdc_tx_tail
    ldr x11, [x9]                     // tail
    sub x12, x10, x11
    and x12, x12, #CDC_TX_RING_MASK
    cbz x12, cdc_done                 // nothing queued
    mov x23, x12                      // n = min(available, 64)
    cmp x23, #64
    b.ls 1f
    mov x23, #64
1:
    mov x24, #0                       // i
cdc_tx_copy:
    cmp x24, x23
    b.hs cdc_tx_send
    adrp x9, cdc_tx_buf
    add x9, x9, :lo12:cdc_tx_buf
    adrp x10, g_usb_cdc_tx_tail
    add x10, x10, :lo12:g_usb_cdc_tx_tail
    ldr x10, [x10]
    add x10, x10, x24
    and x10, x10, #CDC_TX_RING_MASK
    ldrb w11, [x9, x10]
    adrp x9, cdc_tx_pkt
    add x9, x9, :lo12:cdc_tx_pkt
    strb w11, [x9, x24]
    add x24, x24, #1
    b cdc_tx_copy
cdc_tx_send:
    mov x0, #3
    bl usb_ep_select
    mov x0, #CDC_REG_TXCSR
    bl usb_rd16
    tst w0, #1                        // TXCSR_TXPKTRDY: FIFO busy?
    b.ne cdc_done                     // keep data, retry next call
    mov x0, #3
    adrp x1, cdc_tx_pkt
    add x1, x1, :lo12:cdc_tx_pkt
    mov x2, x23
    bl usb_ep_in
    cbnz x0, cdc_done                 // timeout: tail unchanged, retry
    adrp x9, g_usb_cdc_tx_tail
    add x9, x9, :lo12:g_usb_cdc_tx_tail
    ldr x10, [x9]
    add x10, x10, x23
    and x10, x10, #CDC_TX_RING_MASK
    str x10, [x9]

cdc_done:
    mov x0, #0
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

#ifdef USB_EP0_TEST
// usb_cdc_selftest() -> x0 = 0 pass, -1 fail.
.global usb_cdc_selftest
.type usb_cdc_selftest, @function
usb_cdc_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #32                   // [sp+0..1] = "hi" seed src

    mov w10, #0x68                    // 'h'
    strb w10, [sp]
    mov w10, #0x69                    // 'i'
    strb w10, [sp, #1]

    // Case 1 (cdc-tx): EP0 SET_CONFIGURATION via the pump, then a
    // queued "PING" reaches the fake EP3 capture intact.
    adr x0, msg_cdc1
    bl uart_puts
    bl usb_cdc_init
    mov w0, #0                        // bmRequestType: standard, OUT, device
    mov w1, #9                        // SET_CONFIGURATION
    mov w2, #1                        // wValue = config 1
    mov w3, #0
    mov w4, #0
    bl usb_fake_seed_setup
    bl usb_cdc_service
    adrp x9, g_usb_ep0_config
    add x9, x9, :lo12:g_usb_ep0_config
    ldr x9, [x9]
    cmp x9, #1
    b.ne cdc_test_fail
    mov w1, #0x50                     // 'P'
    bl usb_cdc_tx_push
    mov w1, #0x49                     // 'I'
    bl usb_cdc_tx_push
    mov w1, #0x4E                     // 'N'
    bl usb_cdc_tx_push
    mov w1, #0x47                     // 'G'
    bl usb_cdc_tx_push
    bl usb_cdc_service
    mov x0, #3
    bl usb_fake_bulk_tx_len
    cmp x0, #4
    b.ne cdc_test_fail
    mov x0, #3
    bl usb_fake_bulk_tx_ptr
    ldrb w10, [x0]
    cmp w10, #0x50
    b.ne cdc_test_fail
    ldrb w10, [x0, #3]
    cmp w10, #0x47
    b.ne cdc_test_fail
    adr x0, msg_cdc_ok
    bl uart_puts

    // Case 2 (cdc-rx): seeded EP2 packet "hi" lands in the shell
    // UART RX ring byte-for-byte.
    adr x0, msg_cdc2
    bl uart_puts
    mov w19, #512                     // drain any stale ring bytes
cdc_drain:
    bl uart_getc_nb
    cmn w0, #1
    b.eq cdc_drained
    subs w19, w19, #1
    b.ne cdc_drain
    b cdc_test_fail
cdc_drained:
    mov x0, #2
    mov x1, sp
    mov x2, #2
    bl usb_fake_seed_bulk_rx
    bl usb_cdc_service
    bl uart_getc_nb
    cmp w0, #0x68                     // 'h'
    b.ne cdc_test_fail
    bl uart_getc_nb
    cmp w0, #0x69                     // 'i'
    b.ne cdc_test_fail
    bl uart_getc_nb
    cmn w0, #1
    b.ne cdc_test_fail
    adr x0, msg_cdc_ok
    bl uart_puts

    // Case 3 (cdc-reset): INTRUSB RESET deconfigures, flushes the
    // TX ring, and reprograms endpoints without the enable clearing.
    adr x0, msg_cdc3
    bl uart_puts
    mov w1, #0x58                     // 'X'
    bl usb_cdc_tx_push
    adrp x9, g_usb_event_usb
    add x9, x9, :lo12:g_usb_event_usb
    ldr x10, [x9]
    orr x10, x10, #INTRUSB_RESET
    str x10, [x9]
    bl usb_cdc_service
    adrp x9, g_usb_ep0_config
    add x9, x9, :lo12:g_usb_ep0_config
    ldr x9, [x9]
    cbnz x9, cdc_test_fail
    adrp x9, g_usb_cdc_tx_head
    add x9, x9, :lo12:g_usb_cdc_tx_head
    ldr x10, [x9]
    adrp x9, g_usb_cdc_tx_tail
    add x9, x9, :lo12:g_usb_cdc_tx_tail
    ldr x11, [x9]
    cmp x10, x11
    b.ne cdc_test_fail
    adr x0, msg_cdc_ok
    bl uart_puts

    // Leave the data plane disabled so the post-usbtest shell prompt
    // is not teed into the fake endpoints.
    adrp x9, g_usb_cdc_enabled
    add x9, x9, :lo12:g_usb_cdc_enabled
    str xzr, [x9]
    mov x0, #0
    b cdc_test_ret
cdc_test_fail:
    adr x0, msg_cdc_fail
    bl uart_puts
    mov x0, #-1
cdc_test_ret:
    add sp, sp, #32
    ldp x29, x30, [sp], #16
    ret
#endif // USB_EP0_TEST

.section .rodata
msg_cdc1: .asciz "usbtest: cdc-tx ..."
msg_cdc2: .asciz "usbtest: cdc-rx ..."
msg_cdc3: .asciz "usbtest: cdc-reset ..."
msg_cdc_ok: .asciz " ok\r\n"
msg_cdc_fail: .asciz "FAIL\r\n"
