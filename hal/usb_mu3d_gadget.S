// MT6795 MU3D USB2 device path: EP0 control + CDC ACM PIO endpoints.
// Register layout/fields follow the PureXL MT6795 vendor tree's
// ssusb_dev_c_header.h, ssusb_epctl_csr_c_header.h and
// ssusb_usb2_csr_c_header.h. This is intentionally separate from usb_ep0.S,
// which owns the unrelated standalone USB0 MUSB register block.

.equ U3D_DEV,             0x11271000
.equ U3D_EPCTL,           0x11271800
.equ U3D_USB2,            0x11273400
.equ U3D_EPISR,           0x80
.equ U3D_EPIER,           0x84
.equ U3D_LV1IER,          0x04
.equ U3D_LV1IESR,         0x08
.equ U3D_LV1IECR,         0x0C
.equ U3D_BMU_INTR,        0x01
.equ U3D_MAC2_INTR,       0x10
.equ U3D_EP0CSR,          0x100
.equ U3D_RXCOUNT0,        0x108
.equ U3D_TX1CSR0,         0x110
.equ U3D_TX1CSR1,         0x114
.equ U3D_TX1CSR2,         0x118
.equ U3D_RX1CSR0,         0x210
.equ U3D_RX1CSR1,         0x214
.equ U3D_RX1CSR2,         0x218
.equ U3D_RX1CSR3,         0x21C
.equ U3D_FIFO0,           0x300
.equ U3D_COMMON_EN,       0x18
.equ U3D_COMMON_INTR,     0x1C
.equ U3D_POWER_MGMT,      0x04
.equ U3D_DEVICE_CONF,     0x00

.equ EP0_AUTOCLEAR,       0x40000000
.equ EP0_SENDSTALL,       0x02000000
.equ EP0_SENTSTALL,       0x00400000
.equ EP0_DATAEND,         0x00080000
.equ EP0_TXPKTRDY,        0x00040000
.equ EP0_SETUPPKTRDY,     0x00020000
.equ EP0_RXPKTRDY,        0x00010000
.equ EP0_MPS_MASK,        0x000003FF
.equ EP0_MPS,             64
.equ EP0_IN,              0x0001
.equ EP0_OUT,             0x0002
.equ EP0_STATUS,          0x0003
.equ EP0_IDLE,            0
.equ EP0_DATA_IN,         1
.equ EP0_STATUS_OUT,      2
.equ EP0_STATUS_IN,       3
.equ EP0_DATA_OUT,        4
.equ EP0_SET_ADDR,        5
.equ EP0_SET_CONFIG,      9
.equ EP0_GET_CONFIG,      8
.equ EP0_GET_STATUS,      0
.equ EP0_GET_DESC,        6
.equ CDC_SET_LINE,        0x20
.equ CDC_GET_LINE,        0x21
.equ CDC_SET_CONTROL,     0x22
.equ CDC_SEND_BREAK,      0x23
.equ EP_TX_READY,         0x00010000
.equ EP_TX_EMPTY,         0x01000000
.equ EP_RX_READY,         0x00010000
.equ EP_RX_COUNT_MASK,    0x07FF0000
.equ EP_RX_COUNT_SHIFT,   16
.equ EP_SENDSTALL,        0x00200000
.equ EP_TX_RESET,         0x80000000
.equ EP_RX_RESET,         0x80000000
.equ EP_FIFO_SIZE_16,     4
.equ EP_FIFO_SIZE_64,     6
.equ EP_TYPE_BULK,        0
.equ EP_TYPE_INT,         1
.equ CDC_NOTIFY_SERIAL,   0x20
.equ CDC_SERIAL_READY,    0x03          // DCD + DSR while configured
.equ MU3D_USB_INTID,      (32 + 122)    // MT6795 SSUSB SPI 122
.equ USB2_SOFT_CONN_HS,   0x60
.equ USB2_RESET_CONN_DIS, 0x34
.equ U3D_POLL_LIMIT,      0x20000

.section .bss
.balign 8
mu3d_setup:          .skip 8
mu3d_ep0_state:      .skip 8
mu3d_ep0_ptr:        .skip 8
mu3d_ep0_remaining:  .skip 8
mu3d_ep0_addr:       .skip 8
mu3d_ep0_addr_pending: .skip 8
mu3d_ep0_config:     .skip 8
mu3d_cdc_dtr:        .skip 8
mu3d_linecode:       .skip 8
mu3d_rx_packet:      .skip 64
mu3d_fifo_cache_pos: .skip 8
mu3d_fifo_cache_word: .skip 8
mu3d_connected:     .skip 8
mu3d_pending_common: .skip 8
mu3d_serial_state:   .skip 8
mu3d_serial_pending: .skip 8

.global g_mu3d_usb_irq
g_mu3d_usb_irq:      .skip 8

.section .text
.align 4

// Small 32-bit MAC accessors, with x0=offset and w1=value for writes.
.global usb_mu3d_rd
.type usb_mu3d_rd, %function
usb_mu3d_rd:
    movz x9, #0x1000
    movk x9, #0x1127, lsl #16
    ldr w0, [x9, x0]
    dsb sy
    ret
.global usb_mu3d_wr
.type usb_mu3d_wr, %function
usb_mu3d_wr:
    movz x9, #0x1000
    movk x9, #0x1127, lsl #16
    str w1, [x9, x0]
    dsb sy
    ret

// PIO byte transfer helpers. MU3D FIFO windows support byte accesses, as
// used by the vendor mu3d_hal_write_fifo/read_fifo implementation.
.global usb_mu3d_fifo_write
.type usb_mu3d_fifo_write, %function
usb_mu3d_fifo_write:
    movz x9, #0x1300
    movk x9, #0x1127, lsl #16
    strb w1, [x9, x0]
    ret
.global usb_mu3d_fifo_read
.type usb_mu3d_fifo_read, %function
usb_mu3d_fifo_read:
    movz x9, #0x1300
    movk x9, #0x1127, lsl #16
    mov x10, x0
    adrp x11, mu3d_fifo_cache_pos
    add x11, x11, :lo12:mu3d_fifo_cache_pos
    ldr x12, [x11]
    cmp x12, #4
    b.lo 1f
    ldr w13, [x9, x10]
    adrp x14, mu3d_fifo_cache_word
    add x14, x14, :lo12:mu3d_fifo_cache_word
    str x13, [x14]
    mov x12, #0
1:  adrp x14, mu3d_fifo_cache_word
    add x14, x14, :lo12:mu3d_fifo_cache_word
    ldr w13, [x14]
    lsl x14, x12, #3
    lsr x13, x13, x14
    and w0, w13, #0xFF
    add x12, x12, #1
    str x12, [x11]
    ret

usb_mu3d_fifo_reset:
    adrp x9, mu3d_fifo_cache_pos
    add x9, x9, :lo12:mu3d_fifo_cache_pos
    mov x10, #4
    str x10, [x9]
    ret

// Initialize EP0 and static CDC endpoint FIFO layout.
.global usb_mu3d_gadget_init
.type usb_mu3d_gadget_init, %function
usb_mu3d_gadget_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    str xzr, [x9]
    adrp x9, mu3d_ep0_config
    add x9, x9, :lo12:mu3d_ep0_config
    str xzr, [x9]
    adrp x9, mu3d_pending_common
    add x9, x9, :lo12:mu3d_pending_common
    str xzr, [x9]
    adrp x9, mu3d_serial_state
    add x9, x9, :lo12:mu3d_serial_state
    str xzr, [x9]
    adrp x9, mu3d_serial_pending
    add x9, x9, :lo12:mu3d_serial_pending
    str xzr, [x9]
    adrp x9, mu3d_ep0_addr_pending
    add x9, x9, :lo12:mu3d_ep0_addr_pending
    str xzr, [x9]
    adrp x9, mu3d_linecode
    add x9, x9, :lo12:mu3d_linecode
    movz x10, #0xC200
    movk x10, #1, lsl #16
    movk x10, #0x0800, lsl #48
    str x10, [x9]

    // EP0 max packet size and reset; EP1 interrupt IN 16, EP2 bulk OUT 64,
    // EP3 bulk IN 64. TX/RX FIFO address fields use 16-byte units.
    mov x0, #U3D_EP0CSR
    bl usb_mu3d_rd
    bic w0, w0, #EP0_MPS_MASK
    orr w0, w0, #EP0_MPS
    mov w1, w0
    mov x0, #U3D_EP0CSR
    bl usb_mu3d_wr

    movz x20, #0x1110
    movk x20, #0x1127, lsl #16
    // Pulse endpoint-local resets before programming their CSR banks.
    movz x9, #0x1110
    movk x9, #0x1127, lsl #16
    ldr w0, [x9]
    orr w0, w0, #EP_TX_RESET
    str w0, [x9]
    bic w0, w0, #EP_TX_RESET
    str w0, [x9]
    add x9, x9, #0x20
    ldr w0, [x9]
    orr w0, w0, #EP_TX_RESET
    str w0, [x9]
    bic w0, w0, #EP_TX_RESET
    str w0, [x9]
    movz x9, #0x1220
    movk x9, #0x1127, lsl #16
    ldr w0, [x9]
    orr w0, w0, #EP_RX_RESET
    str w0, [x9]
    bic w0, w0, #EP_RX_RESET
    str w0, [x9]

    // TX EP1: interrupt, MPS 16, FIFO [0,16).
    movz x20, #0x1110
    movk x20, #0x1127, lsl #16
    mov w0, #16
    str w0, [x20]
    mov w0, #(EP_TYPE_INT << 4)
    str w0, [x20, #4]
    mov w0, #(EP_FIFO_SIZE_16 << 16)
    str w0, [x20, #8]

    // TX EP3: bulk, MPS 64, FIFO [16,80).
    add x20, x20, #0x20
    mov w0, #64
    str w0, [x20]
    mov w0, #(EP_TYPE_BULK << 4)
    str w0, [x20, #4]
    movz w0, #1
    movk w0, #EP_FIFO_SIZE_64, lsl #16
    str w0, [x20, #8]

    // RX EP2: bulk, MPS 64, FIFO [0,64).
    movz x20, #0x1220
    movk x20, #0x1127, lsl #16
    mov w0, #64
    str w0, [x20]
    mov w0, #(EP_TYPE_BULK << 4)
    str w0, [x20, #4]
    mov w0, #(EP_FIFO_SIZE_64 << 16)
    str w0, [x20, #8]

    // Enable EP0, TX1/TX3, RX2 and reset/connect/disconnect events.
    mov x0, #U3D_EPIER
    movz w1, #0x000B
    movk w1, #4, lsl #16        // EP0 | TX1 | TX3 | RX2
    bl usb_mu3d_wr
    mov x0, #U3D_COMMON_EN
    mov w1, #USB2_RESET_CONN_DIS
    bl usb_mu3d_common_wr
    // Clear stale endpoint/common status, then enable the MU3D level-1
    // endpoint (BMU) and USB2 common (MAC2) sources before routing SPI 122.
    mov x0, #U3D_EPISR
    mov x1, #-1
    bl usb_mu3d_wr
    mov x0, #U3D_COMMON_INTR
    bl usb_mu3d_common_rd
    mov x1, x0
    mov x0, #U3D_COMMON_INTR
    bl usb_mu3d_common_wr
    mov x0, #U3D_LV1IESR
    mov w1, #(U3D_BMU_INTR | U3D_MAC2_INTR)
    bl usb_mu3d_wr
    adrp x9, g_mu3d_usb_irq
    add x9, x9, :lo12:g_mu3d_usb_irq
    mov x10, #MU3D_USB_INTID
    str x10, [x9]
    mov x0, #MU3D_USB_INTID
    mov x1, #0x40
    bl gic_route
    dsb sy
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    mov x0, #0
    ret

// EPCTL window access (x0=offset from 0x11271800).
usb_mu3d_epctl_wr:
    movz x9, #0x1800
    movk x9, #0x1127, lsl #16
    str w1, [x9, x0]
    dsb sy
    ret
usb_mu3d_epctl_rd:
    movz x9, #0x1800
    movk x9, #0x1127, lsl #16
    ldr w0, [x9, x0]
    dsb sy
    ret
usb_mu3d_common_wr:
    movz x9, #0x3400
    movk x9, #0x1127, lsl #16
    str w1, [x9, x0]
    dsb sy
    ret

// Control setup packet reader: fifo0 bytes -> mu3d_setup.
usb_mu3d_read_setup:
    bl usb_mu3d_fifo_reset
    adrp x19, mu3d_setup
    add x19, x19, :lo12:mu3d_setup
    mov x20, #0
1:  cmp x20, #8
    b.hs 2f
    mov x0, #0
    bl usb_mu3d_fifo_read
    strb w0, [x19, x20]
    add x20, x20, #1
    b 1b
2:  ret

// usb_mu3d_ep0_service() processes one SETUP or one pending transfer step.
.global usb_mu3d_ep0_service
.type usb_mu3d_ep0_service, %function
usb_mu3d_ep0_service:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    sub sp, sp, #32
    mov x0, #U3D_EP0CSR
    bl usb_mu3d_rd
    mov w19, w0
    tst w19, #EP0_SENTSTALL
    b.eq 1f
    mov x0, #U3D_EP0CSR
    mov w1, #(EP0_AUTOCLEAR | EP0_SENTSTALL)
    bl usb_mu3d_wr
1:  tst w19, #EP0_SETUPPKTRDY
    b.eq mu3d_ep0_continue
    bl usb_mu3d_read_setup
    // Setup packet ready is W1C; AUTOCLEAR handles data OUT packet ACKs.
    mov x0, #U3D_EP0CSR
    mov w1, #(EP0_AUTOCLEAR | EP0_SETUPPKTRDY)
    bl usb_mu3d_wr
    adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    str xzr, [x9]
    adrp x9, mu3d_setup
    add x9, x9, :lo12:mu3d_setup
    ldrb w21, [x9]
    ldrb w22, [x9, #1]
    ldrh w23, [x9, #2]
    ldrh w24, [x9, #6]
    cmp w22, #EP0_GET_DESC
    b.eq mu3d_get_descriptor
    cmp w22, #EP0_SET_ADDR
    b.eq mu3d_set_address
    cmp w22, #EP0_SET_CONFIG
    b.eq mu3d_set_config
    cmp w22, #EP0_GET_CONFIG
    b.eq mu3d_get_config
    cmp w22, #EP0_GET_STATUS
    b.eq mu3d_get_status
    cmp w22, #CDC_GET_LINE
    b.eq mu3d_get_line
    cmp w22, #CDC_SET_LINE
    b.eq mu3d_set_line
    cmp w22, #CDC_SET_CONTROL
    b.eq mu3d_set_control
    cmp w22, #CDC_SEND_BREAK
    b.eq mu3d_ep0_status
    b mu3d_stall

mu3d_get_descriptor:
    lsr w10, w23, #8
    and w11, w23, #0xFF
    cmp w10, #1
    b.eq 2f
    cmp w10, #2
    b.eq 3f
    cmp w10, #3
    b.ne mu3d_stall
    cmp w11, #0
    b.eq 4f
    cmp w11, #1
    b.eq 5f
    cmp w11, #2
    b.eq 6f
    cmp w11, #3
    b.ne mu3d_stall
    adrp x19, usb_cdc_string_serial
    add x19, x19, :lo12:usb_cdc_string_serial
    mov x20, #10
    b mu3d_start_in
2:  adrp x19, usb_cdc_device_desc
    add x19, x19, :lo12:usb_cdc_device_desc
    mov x20, #18
    b mu3d_start_in
3:  adrp x19, usb_cdc_config_desc
    add x19, x19, :lo12:usb_cdc_config_desc
    mov x20, #67
    b mu3d_start_in
4:  adrp x19, usb_cdc_string_lang
    add x19, x19, :lo12:usb_cdc_string_lang
    mov x20, #4
    b mu3d_start_in
5:  adrp x19, usb_cdc_string_mfr
    add x19, x19, :lo12:usb_cdc_string_mfr
    mov x20, #14
    b mu3d_start_in
6:  adrp x19, usb_cdc_string_product
    add x19, x19, :lo12:usb_cdc_string_product
    mov x20, #30
mu3d_start_in:
    cmp x20, x24
    csel x20, x20, x24, ls
    adrp x9, mu3d_ep0_ptr
    add x9, x9, :lo12:mu3d_ep0_ptr
    str x19, [x9]
    adrp x9, mu3d_ep0_remaining
    add x9, x9, :lo12:mu3d_ep0_remaining
    str x20, [x9]
    mov x10, #EP0_DATA_IN
    adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    str x10, [x9]
    b mu3d_send_in_packet

mu3d_set_address:
    and x10, x23, #0x7F
    adrp x9, mu3d_ep0_addr
    add x9, x9, :lo12:mu3d_ep0_addr
    str x10, [x9]
    mov x10, #1
    adrp x9, mu3d_ep0_addr_pending
    add x9, x9, :lo12:mu3d_ep0_addr_pending
    str x10, [x9]
    b mu3d_ep0_status
mu3d_set_config:
    and x10, x23, #0xFF
    adrp x9, mu3d_ep0_config
    add x9, x9, :lo12:mu3d_ep0_config
    str x10, [x9]
    adrp x9, mu3d_serial_state
    add x9, x9, :lo12:mu3d_serial_state
    cbz x10, 14f
    mov x11, #CDC_SERIAL_READY
    str x11, [x9]
    b 15f
14: str xzr, [x9]
15: adrp x9, mu3d_serial_pending
    add x9, x9, :lo12:mu3d_serial_pending
    mov x11, #1
    str x11, [x9]
    adrp x9, g_usb_ep0_config
    add x9, x9, :lo12:g_usb_ep0_config
    str x10, [x9]
    b mu3d_ep0_status
mu3d_get_config:
    adrp x19, mu3d_ep0_config
    add x19, x19, :lo12:mu3d_ep0_config
    ldrb w10, [x19]
    strb w10, [sp]
    mov x19, sp
    mov x20, #1
    b mu3d_start_in
mu3d_get_status:
    stp xzr, xzr, [sp]
    mov x19, sp
    mov x20, #2
    b mu3d_start_in
mu3d_get_line:
    adrp x19, mu3d_linecode
    add x19, x19, :lo12:mu3d_linecode
    mov x20, #7
    b mu3d_start_in
mu3d_set_line:
    adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    mov x10, #EP0_DATA_OUT
    str x10, [x9]
    b mu3d_ep0_done
mu3d_set_control:
    ldrb w10, [x9, #2]
    and x10, x10, #1
    adrp x9, mu3d_cdc_dtr
    add x9, x9, :lo12:mu3d_cdc_dtr
    str x10, [x9]
    b mu3d_ep0_status
mu3d_ep0_status:
    adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    mov x10, #EP0_STATUS_IN
    str x10, [x9]
    mov x0, #U3D_EP0CSR
    mov w1, #(EP0_AUTOCLEAR | EP0_TXPKTRDY | EP0_DATAEND)
    bl usb_mu3d_wr
    b mu3d_ep0_done

mu3d_stall:
    mov x0, #U3D_EP0CSR
    mov w1, #(EP0_AUTOCLEAR | EP0_SENDSTALL)
    bl usb_mu3d_wr
    mov x0, #-1
    b mu3d_ep0_exit

mu3d_ep0_continue:
    adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    ldr x20, [x9]
    cmp x20, #EP0_DATA_IN
    b.eq mu3d_data_in_continue
    cmp x20, #EP0_STATUS_OUT
    b.eq mu3d_status_out_continue
    cmp x20, #EP0_STATUS_IN
    b.eq mu3d_status_in_continue
    cmp x20, #EP0_DATA_OUT
    b.eq mu3d_data_out_continue
    mov x0, #1
    b mu3d_ep0_exit
mu3d_data_in_continue:
    mov x0, #U3D_EP0CSR
    bl usb_mu3d_rd
    tst w0, #EP0_TXPKTRDY
    b.ne mu3d_ep0_done
    adrp x9, mu3d_ep0_remaining
    add x9, x9, :lo12:mu3d_ep0_remaining
    ldr x10, [x9]
    cbz x10, 9f
    b mu3d_send_in_packet
9:  adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    mov x10, #EP0_STATUS_OUT
    str x10, [x9]
    b mu3d_ep0_done
mu3d_status_out_continue:
    mov x0, #U3D_EP0CSR
    bl usb_mu3d_rd
    tst w0, #EP0_RXPKTRDY
    b.eq mu3d_ep0_done
    mov x0, #U3D_EP0CSR
    mov w1, #(EP0_AUTOCLEAR | EP0_RXPKTRDY)
    bl usb_mu3d_wr
    adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    str xzr, [x9]
    b mu3d_ep0_done
mu3d_data_out_continue:
    mov x0, #U3D_EP0CSR
    bl usb_mu3d_rd
    tst w0, #EP0_RXPKTRDY
    b.eq mu3d_ep0_done
    mov x0, #U3D_RXCOUNT0
    bl usb_mu3d_rd
    and x20, x0, #0x3FF
    adrp x19, mu3d_linecode
    add x19, x19, :lo12:mu3d_linecode
    bl usb_mu3d_fifo_reset
    mov x21, #0
7:  cmp x21, x20
    b.hs 8f
    cmp x21, #7
    b.hs 8f
    mov x0, #0
    bl usb_mu3d_fifo_read
    strb w0, [x19, x21]
    add x21, x21, #1
    b 7b
8:  mov x0, #U3D_EP0CSR
    mov w1, #(EP0_AUTOCLEAR | EP0_RXPKTRDY | EP0_DATAEND)
    bl usb_mu3d_wr
    adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    mov x10, #EP0_STATUS_IN
    str x10, [x9]
    b mu3d_ep0_status
mu3d_status_in_continue:
    mov x0, #U3D_EP0CSR
    bl usb_mu3d_rd
    tst w0, #EP0_TXPKTRDY
    b.ne mu3d_ep0_done
    adrp x9, mu3d_ep0_addr_pending
    add x9, x9, :lo12:mu3d_ep0_addr_pending
    ldr x10, [x9]
    cbz x10, 10f
    str xzr, [x9]
    adrp x9, mu3d_ep0_addr
    add x9, x9, :lo12:mu3d_ep0_addr
    ldr x10, [x9]
    mov x0, #U3D_DEVICE_CONF
    bl usb_mu3d_epctl_rd
    bic w0, w0, #0x7F000000
    orr w0, w0, w10, lsl #24
    mov x1, x0
    mov x0, #U3D_DEVICE_CONF
    bl usb_mu3d_epctl_wr
10: adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    str xzr, [x9]
    b mu3d_ep0_done

mu3d_send_in_packet:
    adrp x9, mu3d_ep0_ptr
    add x9, x9, :lo12:mu3d_ep0_ptr
    ldr x19, [x9]
    adrp x9, mu3d_ep0_remaining
    add x9, x9, :lo12:mu3d_ep0_remaining
    ldr x20, [x9]
    mov x21, x20
    cmp x21, #64
    csel x21, x21, xzr, ls
    mov x22, #0
11: cmp x22, x21
    b.hs 12f
    ldrb w1, [x19, x22]
    mov x0, #0
    bl usb_mu3d_fifo_write
    add x22, x22, #1
    b 11b
12: add x19, x19, x21
    sub x20, x20, x21
    adrp x9, mu3d_ep0_ptr
    add x9, x9, :lo12:mu3d_ep0_ptr
    str x19, [x9]
    adrp x9, mu3d_ep0_remaining
    add x9, x9, :lo12:mu3d_ep0_remaining
    str x20, [x9]
    dsb sy
    mov x0, #U3D_EP0CSR
    mov w1, #(EP0_AUTOCLEAR | EP0_TXPKTRDY)
    cbnz x20, 13f
    orr w1, w1, #EP0_DATAEND
13: bl usb_mu3d_wr
    cbnz x20, mu3d_ep0_done
    // final data packet enters the status OUT phase after the host ACK.
    adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    mov x10, #EP0_STATUS_OUT
    str x10, [x9]
mu3d_ep0_done:
    mov x0, #0
mu3d_ep0_exit:
    add sp, sp, #32
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// MU3D CDC service: poll EP0, receive EP2 OUT bytes into shell input,
// and send the UART tee ring through EP3 IN in 64-byte packets.
.global usb_mu3d_cdc_service
.type usb_mu3d_cdc_service, %function
usb_mu3d_cdc_service:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    adrp x9, mu3d_connected
    add x9, x9, :lo12:mu3d_connected
    ldr x10, [x9]
    cbnz x10, 0f
    mov x10, #1
    str x10, [x9]
    mov x0, #U3D_POWER_MGMT
    mov w1, #USB2_SOFT_CONN_HS
    bl usb_mu3d_common_wr
0:
    bl usb_mu3d_ep0_service
    // Reset/disconnect returns endpoint toggles and config to zero.
    // Atomically take IRQ-latched common events, then merge a fresh status
    // read so polling remains a fallback if an interrupt was masked.
1:  adrp x9, mu3d_pending_common
    add x9, x9, :lo12:mu3d_pending_common
    ldxr x19, [x9]
    stxr w10, xzr, [x9]
    cbnz w10, 1b
    mov x0, #U3D_COMMON_INTR
    bl usb_mu3d_common_rd
    orr x19, x19, x0
    cbz x19, 1f
    mov x0, #U3D_COMMON_INTR
    mov x1, x19
    bl usb_mu3d_common_wr
    mov w9, #0x24
    tst w19, w9
    b.eq 1f
    adrp x9, g_usb_ep0_config
    add x9, x9, :lo12:g_usb_ep0_config
    str xzr, [x9]
    adrp x9, mu3d_ep0_config
    add x9, x9, :lo12:mu3d_ep0_config
    str xzr, [x9]
    adrp x9, mu3d_ep0_state
    add x9, x9, :lo12:mu3d_ep0_state
    str xzr, [x9]
    adrp x9, mu3d_ep0_addr_pending
    add x9, x9, :lo12:mu3d_ep0_addr_pending
    str xzr, [x9]
    adrp x9, mu3d_cdc_dtr
    add x9, x9, :lo12:mu3d_cdc_dtr
    str xzr, [x9]
    adrp x9, mu3d_serial_state
    add x9, x9, :lo12:mu3d_serial_state
    str xzr, [x9]
    adrp x9, mu3d_serial_pending
    add x9, x9, :lo12:mu3d_serial_pending
    mov x10, #1
    str x10, [x9]
    adrp x9, g_usb_cdc_tx_head
    add x9, x9, :lo12:g_usb_cdc_tx_head
    ldr x10, [x9]
    adrp x9, g_usb_cdc_tx_tail
    add x9, x9, :lo12:g_usb_cdc_tx_tail
    str x10, [x9]
1:  adrp x9, g_usb_ep0_config
    add x9, x9, :lo12:g_usb_ep0_config
    ldr x9, [x9]
    cbz x9, 9f

    // CDC SERIAL_STATE notification on interrupt IN EP1 (10-byte class
    // notification; DCD/DSR indicate a configured, ready device).
    adrp x9, mu3d_serial_pending
    add x9, x9, :lo12:mu3d_serial_pending
    ldr x10, [x9]
    cbz x10, 2f
    mov x0, #U3D_TX1CSR0
    bl usb_mu3d_rd
    tst w0, #EP_TX_READY
    b.ne 2f
    mov x0, #0x10
    mov w1, #0xA1
    bl usb_mu3d_fifo_write
    mov x0, #0x10
    mov w1, #CDC_NOTIFY_SERIAL
    bl usb_mu3d_fifo_write
    mov x0, #0x10
    mov w1, #0
    bl usb_mu3d_fifo_write
    mov x0, #0x10
    mov w1, #0
    bl usb_mu3d_fifo_write
    mov x0, #0x10
    mov w1, #0
    bl usb_mu3d_fifo_write
    mov x0, #0x10
    mov w1, #0
    bl usb_mu3d_fifo_write
    mov x0, #0x10
    mov w1, #2
    bl usb_mu3d_fifo_write
    mov x0, #0x10
    mov w1, #0
    bl usb_mu3d_fifo_write
    adrp x9, mu3d_serial_state
    add x9, x9, :lo12:mu3d_serial_state
    ldr x10, [x9]
    mov x0, #0x10
    and w1, w10, #0xFF
    bl usb_mu3d_fifo_write
    mov x0, #0x10
    lsr w1, w10, #8
    bl usb_mu3d_fifo_write
    dsb sy
    mov x0, #U3D_TX1CSR0
    mov w1, #EP_TX_READY
    bl usb_mu3d_wr
    adrp x9, mu3d_serial_pending
    add x9, x9, :lo12:mu3d_serial_pending
    str xzr, [x9]

2:  // RX EP2: read count and bytes, then W1C RXPKTRDY.
    mov x0, #(U3D_RX1CSR0 + 0x10)
    bl usb_mu3d_rd
    tst w0, #EP_RX_READY
    b.eq 4f
    mov x0, #(U3D_RX1CSR3 + 0x10)
    bl usb_mu3d_rd
    ubfx x20, x0, #16, #11
    cmp x20, #64
    mov x10, #64
    csel x20, x20, x10, ls
    mov x21, #0
    bl usb_mu3d_fifo_reset
2:  cmp x21, x20
    b.hs 3f
    mov x0, #0x20
    bl usb_mu3d_fifo_read
    bl uart_rx_push
    add x21, x21, #1
    b 2b
3:  mov x0, #(U3D_RX1CSR0 + 0x10)
    mov w1, #EP_RX_READY
    bl usb_mu3d_wr

4:  // TX EP3: send queued shell/UART bytes while host is polling.
    adrp x9, g_usb_cdc_tx_head
    add x9, x9, :lo12:g_usb_cdc_tx_head
    ldr x20, [x9]
    adrp x9, g_usb_cdc_tx_tail
    add x9, x9, :lo12:g_usb_cdc_tx_tail
    ldr x21, [x9]
    cmp x20, x21
    b.eq 9f
    mov x0, #(U3D_TX1CSR0 + 0x20)
    bl usb_mu3d_rd
    tst w0, #EP_TX_READY
    b.ne 9f
    mov x22, #0
5:  cmp x22, #64
    b.hs 6f
    cmp x21, x20
    b.eq 6f
    adrp x9, cdc_tx_buf
    add x9, x9, :lo12:cdc_tx_buf
    and x10, x21, #0x7FF
    ldrb w1, [x9, x10]
    mov x0, #0x30
    bl usb_mu3d_fifo_write
    add x21, x21, #1
    add x22, x22, #1
    b 5b
6:  dsb sy
    mov x0, #(U3D_TX1CSR0 + 0x20)
    mov w1, #EP_TX_READY
    bl usb_mu3d_wr
    adrp x9, g_usb_cdc_tx_tail
    add x9, x9, :lo12:g_usb_cdc_tx_tail
    str x21, [x9]
9:
    // Re-arm MU3D level-1 sources after cooperative service drains CSRs.
    mov x0, #U3D_LV1IESR
    mov w1, #(U3D_BMU_INTR | U3D_MAC2_INTR)
    bl usb_mu3d_wr
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    mov x0, #0
    ret

usb_mu3d_common_rd:
    movz x9, #0x3400
    movk x9, #0x1127, lsl #16
    ldr w0, [x9, x0]
    dsb sy
    ret

// MU3D IRQ top half. SPI 122 is level-sensitive: drain the enabled child
// status registers here, latch their bits for the cooperative CDC service,
// and let that service do endpoint/control work outside IRQ context.
.global usb_mu3d_irq_handler
.type usb_mu3d_irq_handler, %function
usb_mu3d_irq_handler:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    movz x9, #0x1000
    movk x9, #0x1127, lsl #16
    ldr w19, [x9, #U3D_LV1IER]
    ldr w20, [x9, #0x00]
    and w20, w20, w19
    cbz w20, 3f
    // SPI 122 is level-sensitive and endpoint CSRs are drained in thread
    // context (usb_mu3d_cdc_service). Mask the asserted LV1 sources here
    // to prevent an instant IRQ storm on CPU0; cdc_service re-arms them.
    str w20, [x9, #U3D_LV1IECR]
    dsb sy
    tst w20, #U3D_BMU_INTR
    b.eq 1f
    ldr w10, [x9, #U3D_EPIER]
    ldr w11, [x9, #U3D_EPISR]
    and w13, w11, w10
    cbz w13, 1f
    str w13, [x9, #U3D_EPISR]
    dsb sy
1:  tst w20, #U3D_MAC2_INTR
    b.eq 3f
    movz x10, #0x3400
    movk x10, #0x1127, lsl #16
    ldr w11, [x10, #U3D_COMMON_INTR]
    ldr w12, [x10, #U3D_COMMON_EN]
    and w11, w11, w12
    cbz w11, 3f
    str w11, [x10, #U3D_COMMON_INTR]
    dsb sy
    adrp x10, mu3d_pending_common
    add x10, x10, :lo12:mu3d_pending_common
4:  ldxr x12, [x10]
    orr x12, x12, x11
    stxr w13, x12, [x10]
    cbnz w13, 4b
3:  ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

