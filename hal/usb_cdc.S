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

// Fastboot vendor command opcodes
.equ FASTBOOT_CMD_RESET,       0x00
.equ FASTBOOT_CMD_FLASH_CACHE, 0x01
.equ FASTBOOT_CMD_REBOOT,    0x02

// EP indices for bulk endpoints
.equ EP2_BULK_OUT,           0x02   // bulk OUT endpoint (data received from host)
.equ EP3_BULK_IN,            0x83   // bulk IN endpoint (data sent to host, bit 7 set)

// USB request types for fastboot vendor protocol
.equ FASTBOOT_VENDOR_REQUEST,       0x21   // host-to-device class request
.equ FASTBOOT_VALUE_INDEX,    0x0000
.equ FASTBOOT_VALUE_LENGTH,   0x0000

.section .bss
.balign 8
.global g_usb_cdc_enabled
g_usb_cdc_enabled:  .skip 8           // 1 after usb_cdc_init
.global g_usb_cdc_tx_head
g_usb_cdc_tx_head:  .skip 8           // producer index (uart_putc tee)
.global g_usb_cdc_tx_tail
g_usb_cdc_tx_tail:  .skip 8           // consumer index (usb_cdc_service)
g_usb_framing_mode: .skip 8           // 0=text, 1=binary frame (#59)
g_usb_frame_len:    .skip 8           // expected payload length
g_usb_frame_pos:    .skip 8           // received payload bytes
g_usb_frame_crc:    .skip 4           // expected crc32 (LE)
g_usb_frame_skip:   .skip 8           // 1 = next payload byte is stuff
.global cdc_tx_buf
cdc_tx_buf:         .skip 2048
cdc_rx_buf:         .skip 64
cdc_tx_pkt:         .skip 64
g_usb_frame_buf:    .skip 256         // binary frame payload buffer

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
    adrp x9, g_usb_framing_mode
    add x9, x9, :lo12:g_usb_framing_mode
    str xzr, [x9]                       // framing_mode = 0 (text)
    adrp x9, g_usb_frame_len
    add x9, x9, :lo12:g_usb_frame_len
    str xzr, [x9]
    adrp x9, g_usb_frame_pos
    add x9, x9, :lo12:g_usb_frame_pos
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
#ifdef PLATFORM_MT6795
    b usb_mu3d_cdc_service
#endif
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
    adrp x9, g_usb_framing_mode
    add x9, x9, :lo12:g_usb_framing_mode
    str xzr, [x9]                     // abort any partial frame (#59)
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
    adrp x13, g_usb_framing_mode
    add x13, x13, :lo12:g_usb_framing_mode
    ldr x14, [x13]
    cbnz x14, rx_binary_call
    cmp w10, #0x1b
    b.ne rx_push
    mov x15, #1
    str x15, [x13]
    adrp x13, g_usb_frame_pos
    add x13, x13, :lo12:g_usb_frame_pos
    str xzr, [x13]
    adrp x13, g_usb_frame_len
    add x13, x13, :lo12:g_usb_frame_len
    str xzr, [x13]
    adrp x13, g_usb_frame_skip
    add x13, x13, :lo12:g_usb_frame_skip
    str xzr, [x13]
    add x21, x21, #1
    b cdc_rx_loop
rx_push:
    mov w0, w10
    bl uart_rx_push
    add x21, x21, #1
    b cdc_rx_loop
rx_binary_call:
    bl cdc_rx_binary_byte
    add x21, x21, #1
    b cdc_rx_loop

    // cdc_rx_binary_byte(w10 = byte) — one byte of a framed packet (#59).
    // State lives in BSS globals (persists across EP2 packets / calls).
    // Wire: ESC len crc32le stuffed(payload). payload byte == ESC is sent
    // as ESC,0x00; the stuff byte is skipped here. On completion the CRC
    // is verified (gpt_crc32, zlib convention) and cdc_frame_dispatch runs.
    // Preserves x21/x22 (RX loop indices) and x19/x20.
cdc_rx_binary_byte:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x13, g_usb_frame_skip
    add x13, x13, :lo12:g_usb_frame_skip
    ldr x14, [x13]
    cbz x14, bb1
    str xzr, [x13]
    adrp x13, g_usb_frame_pos
    add x13, x13, :lo12:g_usb_frame_pos
    ldr x15, [x13]
    adrp x12, g_usb_frame_buf
    add x12, x12, :lo12:g_usb_frame_buf
    sub x16, x15, #5
    mov w11, #0x1b
    strb w11, [x12, x16]
    add x15, x15, #1
    str x15, [x13]
    b bb_complete
bb1:
    adrp x13, g_usb_frame_pos
    add x13, x13, :lo12:g_usb_frame_pos
    ldr x15, [x13]
    cmp x15, #0
    b.ne bb2
    adrp x13, g_usb_frame_len
    add x13, x13, :lo12:g_usb_frame_len
    str x10, [x13]
    // ---- bounds check: g_usb_frame_buf is 256 B; cap len at 254 ----
    adrp x13, g_usb_frame_len
    add x13, x13, :lo12:g_usb_frame_len
    ldr x16, [x13]
    cmp x16, #254
    b.gt abort_frame
    mov x15, #1
    adrp x13, g_usb_frame_pos
    add x13, x13, :lo12:g_usb_frame_pos
    str x15, [x13]
    b bb_ret
abort_frame:
    // len > 254: reset framing state and abort this frame
    adrp x13, g_usb_framing_mode
    add x13, x13, :lo12:g_usb_framing_mode
    str xzr, [x13]
    adrp x13, g_usb_frame_pos
    add x13, x13, :lo12:g_usb_frame_pos
    str xzr, [x13]
    adrp x13, g_usb_frame_len
    add x13, x13, :lo12:g_usb_frame_len
    str xzr, [x13]
    b bb_ret
bb2:
    cmp x15, #5
    b.lo bb_crc
    cmp w10, #0x1b
    b.ne bb_store
    adrp x13, g_usb_frame_skip
    add x13, x13, :lo12:g_usb_frame_skip
    mov x14, #1
    str x14, [x13]
    b bb_ret
bb_store:
    adrp x12, g_usb_frame_buf
    add x12, x12, :lo12:g_usb_frame_buf
    sub x16, x15, #5
    strb w10, [x12, x16]
    add x15, x15, #1
    adrp x13, g_usb_frame_pos
    add x13, x13, :lo12:g_usb_frame_pos
    str x15, [x13]
    b bb_complete
bb_crc:
    sub x16, x15, #1
    adrp x12, g_usb_frame_crc
    add x12, x12, :lo12:g_usb_frame_crc
    strb w10, [x12, x16]
    add x15, x15, #1
    adrp x13, g_usb_frame_pos
    add x13, x13, :lo12:g_usb_frame_pos
    str x15, [x13]
    cmp x15, #5
    b.ne bb_ret
    adrp x13, g_usb_frame_len
    add x13, x13, :lo12:g_usb_frame_len
    ldr x16, [x13]
    cbz x16, bb_complete
    b bb_ret
bb_complete:
    adrp x13, g_usb_frame_pos
    add x13, x13, :lo12:g_usb_frame_pos
    ldr x15, [x13]
    adrp x13, g_usb_frame_len
    add x13, x13, :lo12:g_usb_frame_len
    ldr x16, [x13]
    add x16, x16, #5
    cmp x15, x16
    b.ne bb_ret
    mov x0, #-1
    adrp x1, g_usb_frame_buf
    add x1, x1, :lo12:g_usb_frame_buf
    adrp x13, g_usb_frame_len
    add x13, x13, :lo12:g_usb_frame_len
    ldr x2, [x13]
    bl gpt_crc32
    mvn w0, w0
    adrp x13, g_usb_frame_crc
    add x13, x13, :lo12:g_usb_frame_crc
    ldr w17, [x13]
    cmp w0, w17
    b.ne bb_bad
    bl cdc_frame_dispatch
bb_bad:
    // Reset framing state for next frame
    adrp x13, g_usb_framing_mode
    add x13, x13, :lo12:g_usb_framing_mode
    str xzr, [x13]
    adrp x13, g_usb_frame_pos
    add x13, x13, :lo12:g_usb_frame_pos
    str xzr, [x13]
    adrp x13, g_usb_frame_len
    add x13, x13, :lo12:g_usb_frame_len
    str xzr, [x13]
bb_ret:
    ldp x29, x30, [sp], #16
    ret

// cdc_frame_dispatch() — handle one CRC-valid frame (#59). Payload:
// [op][path_len][path][data...]; op 1=PUSH 2=PULL 3=LIST (root level;
// a single leading '/' is stripped). Builds the response payload in
// g_usb_frame_buf and queues it framed via usb_cdc_tx_push (df_send).
// Preserves x21/x22. Builds without ainafs.S get a plain error frame.
cdc_frame_dispatch:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w26, #0
    adrp x28, g_usb_frame_buf
    add x28, x28, :lo12:g_usb_frame_buf
    adrp x13, g_usb_frame_len
    add x13, x13, :lo12:g_usb_frame_len
    ldr x27, [x13]
    cbz x27, df_err
    ldrb w26, [x28]
    cmp x27, #2
    b.lo df_err
    ldrb w14, [x28, #1]
    mov x25, x14
    cbz x25, df_err
    add x14, x25, #2
    cmp x14, x27
    b.hi df_err
#if defined(PLATFORM_MT6795) || defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
    adrp x13, g_fs_mounted
    add x13, x13, :lo12:g_fs_mounted
    ldr x13, [x13]
    cbz x13, df_err
    mov x24, #2
    ldrb w14, [x28, x24]
    cmp w14, #0x2f
    b.ne df_path_ready
    add x24, x24, #1
    sub x25, x25, #1
df_path_ready:
    cmp w26, #1
    b.eq df_push
    cmp w26, #2
    b.eq df_pull
    cmp w26, #3
    b.eq df_list
    b df_err
df_push:
    cbz x25, df_err
    mov x15, x24
    add x16, x24, x25
df_push_scan:
    cmp x15, x16
    b.hs df_push_go
    ldrb w14, [x28, x15]
    cmp w14, #0x2f
    b.eq df_err
    add x15, x15, #1
    b df_push_scan
df_push_go:
    adrp x0, g_fs_root_inode
    add x0, x0, :lo12:g_fs_root_inode
    ldr x0, [x0]
    mov x20, x0
    mov x0, x20
    add x1, x28, x24
    mov x2, x25
    bl afs_unlink
    mov x0, x20
    add x1, x28, x24
    mov x2, x25
    movz x3, #0x81a4
    bl afs_create
    cmp x0, #0
    b.lt df_err
    mov x19, x0
    mov x0, x19
    mov x1, xzr
    add x2, x28, x16
    sub x3, x27, x16
    mov x23, x3
    bl afs_write_file
    cmp x0, x23
    b.ne df_err
    strb w26, [x28]
    mov w14, #0
    strb w14, [x28, #1]
    mov x27, #2
    b df_send
df_pull:
    cbz x25, df_err
    mov x15, x24
    add x16, x24, x25
df_pull_scan:
    cmp x15, x16
    b.hs df_pull_go
    ldrb w14, [x28, x15]
    cmp w14, #0x2f
    b.eq df_err
    add x15, x15, #1
    b df_pull_scan
df_pull_go:
    adrp x0, g_fs_root_inode
    add x0, x0, :lo12:g_fs_root_inode
    ldr x0, [x0]
    add x1, x28, x24
    mov x2, x25
    bl afs_lookup
    cmp x0, #0
    b.lt df_err
    mov x19, x0
    mov x0, x19
    mov x1, xzr
    add x2, x28, #1
    mov x3, #254
    bl afs_read_file
    cmp x0, #0
    b.lt df_err
    add x27, x0, #1
    strb w26, [x28]
    b df_send
df_list:
    cbz x25, df_list_root
    mov x15, x24
    add x16, x24, x25
df_list_scan:
    cmp x15, x16
    b.hs df_list_go
    ldrb w14, [x28, x15]
    cmp w14, #0x2f
    b.eq df_err
    add x15, x15, #1
    b df_list_scan
df_list_go:
    adrp x0, g_fs_root_inode
    add x0, x0, :lo12:g_fs_root_inode
    ldr x0, [x0]
    add x1, x28, x24
    mov x2, x25
    bl afs_lookup
    cmp x0, #0
    b.lt df_err
    mov x19, x0
    b df_list_read
df_list_root:
    adrp x19, g_fs_root_inode
    add x19, x19, :lo12:g_fs_root_inode
    ldr x19, [x19]
df_list_read:
    mov x0, x19
    add x1, x28, #1
    mov x2, #254
    bl afs_read_dir
    cmp x0, #0
    b.lt df_err
    cmp x0, #254
    b.ls df_list_ok
    mov x0, #254
df_list_ok:
    add x27, x0, #1
    strb w26, [x28]
    b df_send
#else
    b df_err
#endif
df_err:
    strb w26, [x28]
    mov w14, #0xff
    strb w14, [x28, #1]
    mov x27, #2
df_send:
    mov x0, #-1
    mov x1, x28
    mov x2, x27
    bl gpt_crc32
    mvn w0, w0
    mov x23, x0
    mov w1, #0x1b
    bl usb_cdc_tx_push
    mov w1, w27
    bl usb_cdc_tx_push
    mov w1, w23
    bl usb_cdc_tx_push
    lsr w1, w23, #8
    bl usb_cdc_tx_push
    lsr w1, w23, #16
    bl usb_cdc_tx_push
    lsr w1, w23, #24
    bl usb_cdc_tx_push
    mov x25, #0
df_send_loop:
    cmp x25, x27
    b.hs df_send_done
    ldrb w14, [x28, x25]
    cmp w14, #0x1b
    b.ne df_send_plain
    mov w1, #0x1b
    bl usb_cdc_tx_push
    mov w1, #0
    bl usb_cdc_tx_push
    b df_send_next
df_send_plain:
    mov w1, w14
    bl usb_cdc_tx_push
df_send_next:
    add x25, x25, #1
    b df_send_loop
df_send_done:
    ldp x29, x30, [sp], #16
    ret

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

    // Case 4 (cdc-frame): a seeded framed PULL packet is parsed,
    // CRC-checked and answered with a framed error (this build has
    // no ainafs link, so dispatch takes the df_err path), without
    // leaking any frame bytes into the shell UART RX ring.
    adr x0, msg_cdc4
    bl uart_puts
    bl usb_cdc_init                    // fresh data plane, text mode
    mov w0, #0
    mov w1, #9                         // SET_CONFIGURATION
    mov w2, #1
    mov w3, #0
    mov w4, #0
    bl usb_fake_seed_setup
    bl usb_cdc_service                 // latch config = 1
    // payload at [sp+8]: [op=2 PULL][path_len=1]['x']
    mov w10, #2
    strb w10, [sp, #8]
    mov w10, #1
    strb w10, [sp, #9]
    mov w10, #0x78                     // 'x'
    strb w10, [sp, #10]
    mov x0, #-1
    add x1, sp, #8
    mov x2, #3
    bl gpt_crc32
    mvn w0, w0                         // zlib convention
    // wire at [sp+16]: ESC len crc32le payload (no ESC bytes to stuff)
    mov w11, #0x1b
    strb w11, [sp, #16]
    mov w11, #3
    strb w11, [sp, #17]
    strb w0, [sp, #18]
    lsr w11, w0, #8
    strb w11, [sp, #19]
    lsr w11, w0, #16
    strb w11, [sp, #20]
    lsr w11, w0, #24
    strb w11, [sp, #21]
    mov w11, #2
    strb w11, [sp, #22]
    mov w11, #1
    strb w11, [sp, #23]
    mov w11, #0x78
    strb w11, [sp, #24]
    mov x0, #2
    add x1, sp, #16
    mov x2, #9
    bl usb_fake_seed_bulk_rx
    bl usb_cdc_service                 // parse frame, dispatch, reply
    mov x0, #3
    bl usb_fake_bulk_tx_len
    cmp x0, #8                         // ESC len crc32(4) payload(2)
    b.ne cdc_test_fail
    mov x0, #3
    bl usb_fake_bulk_tx_ptr
    mov x19, x0                        // reply packet (gpt_crc32 keeps x19)
    ldrb w10, [x19]
    cmp w10, #0x1b                     // ESC
    b.ne cdc_test_fail
    ldrb w10, [x19, #1]
    cmp w10, #2                        // response length
    b.ne cdc_test_fail
    ldrb w10, [x19, #6]
    cmp w10, #2                        // echoed op (PULL)
    b.ne cdc_test_fail
    ldrb w10, [x19, #7]
    cmp w10, #0xff                     // error status (no AFS link)
    b.ne cdc_test_fail
    ldrb w10, [x19, #2]                // stored response CRC (LE)
    ldrb w11, [x19, #3]
    orr w10, w10, w11, lsl #8
    ldrb w11, [x19, #4]
    orr w10, w10, w11, lsl #16
    ldrb w11, [x19, #5]
    orr w10, w10, w11, lsl #24
    mov w20, w10                       // preserved across gpt_crc32
    mov x0, #-1
    add x1, x19, #6
    mov x2, #2
    bl gpt_crc32
    mvn w0, w0
    cmp w0, w20
    b.ne cdc_test_fail
    adrp x9, g_usb_framing_mode        // back in text mode
    add x9, x9, :lo12:g_usb_framing_mode
    ldr x10, [x9]
    cbnz x10, cdc_test_fail
    bl uart_getc_nb                    // nothing leaked to the shell
    cmn w0, #1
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
msg_cdc4: .asciz "usbtest: cdc-frame ..."
msg_cdc_ok: .asciz " ok\r\n"
msg_cdc_fail: .asciz "FAIL\r\n"
