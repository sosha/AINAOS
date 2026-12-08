// drivers/i2c_mtk.S — Bounded MT6795 I2C2 driver and Synaptics DSX touch probe (#44, #45).
//
// Targets I2C2@0x11009000 (MT6795 mt_i2c.h) and slave 0x20 (synaptics_dsx_i2c).
// Every MMIO poll loop has a strict iteration bound so hardware bring-up never stalls.

.equ MT_I2C2_BASE,      0x11009000
.equ I2C_DATA_PORT,     0x00
.equ I2C_SLAVE_ADDR,    0x04
.equ I2C_INTR_MASK,     0x08
.equ I2C_INTR_STAT,     0x0C
.equ I2C_CONTROL,       0x10
.equ I2C_TRANSFER_LEN,  0x14
.equ I2C_TRANSAC_LEN,   0x18
.equ I2C_DELAY_LEN,     0x1C
.equ I2C_TIMING,        0x20
.equ I2C_START,         0x24
.equ I2C_FIFO_ADDR_CLR, 0x38
.equ I2C_SOFTRESET,     0x50

.equ SYN_I2C_ADDR,      0x20
.equ I2C_POLL_LIMIT,    20000
.equ ETIMEDOUT_I2C,     -110
.equ EIO_ACKERR,        -121

.section .bss
.balign 8
.global g_i2c_probe_rc
g_i2c_probe_rc:  .zero 8
.global g_touch_last_x
g_touch_last_x:  .zero 4
.global g_touch_last_y
g_touch_last_y:  .zero 4
g_touch_mock_id: .zero 4

.section .text
.align 4

// i2c2_init() — reset & prepare MT6795 I2C2 controller safely
.global i2c2_init
.type i2c2_init, @function
i2c2_init:
#ifdef PLATFORM_MT6795
    movz x9, #(MT_I2C2_BASE >> 16), lsl #16
    movk x9, #(MT_I2C2_BASE & 0xFFFF)
    mov w10, #1
    str w10, [x9, #I2C_SOFTRESET]
    dsb sy
    str wzr, [x9, #I2C_INTR_MASK]
    mov w10, #0x07
    str w10, [x9, #I2C_INTR_STAT]
    mov w10, #0x1303                 // ~100 kHz safe timing divider
    str w10, [x9, #I2C_TIMING]
    mov w10, #2
    str w10, [x9, #I2C_DELAY_LEN]
    dsb sy
#endif
    ret

// i2c2_write_read(w0 = addr7, x1 = wr_buf, w2 = wr_len, x3 = rd_buf, w4 = rd_len) -> x0 = 0 or -errno
.global i2c2_write_read
.type i2c2_write_read, @function
i2c2_write_read:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov w19, w0                      // addr7
    mov x20, x1                      // wr_buf
    mov w21, w2                      // wr_len
    mov x22, x3                      // rd_buf

#ifdef PLATFORM_MT6795
    movz x9, #(MT_I2C2_BASE >> 16), lsl #16
    movk x9, #(MT_I2C2_BASE & 0xFFFF)

    mov w10, #1
    str w10, [x9, #I2C_FIFO_ADDR_CLR]
    mov w10, #0x07
    str w10, [x9, #I2C_INTR_STAT]

    // Write bytes into DATA_PORT
    mov w11, #0
1:
    cmp w11, w21
    b.hs 2f
    ldrb w12, [x20, x11]
    str w12, [x9, #I2C_DATA_PORT]
    add w11, w11, #1
    b 1b
2:
    lsl w10, w19, #1                 // write phase slave addr
    str w10, [x9, #I2C_SLAVE_ADDR]

    cbz w4, wr_only
    // Combined write + read (DIR_CHANGE + RS_MUL_CNFG)
    mov w10, #0x16                   // DIR_CHANGE(4) | CLK_EXT_EN(2) | RS_MUL_CNFG(16)
    str w10, [x9, #I2C_CONTROL]
    lsl w10, w4, #8
    orr w10, w10, w21
    str w10, [x9, #I2C_TRANSFER_LEN]
    mov w10, #2
    str w10, [x9, #I2C_TRANSAC_LEN]
    b start_xfer

wr_only:
    mov w10, #0x02                   // CLK_EXT_EN
    str w10, [x9, #I2C_CONTROL]
    str w21, [x9, #I2C_TRANSFER_LEN]
    mov w10, #1
    str w10, [x9, #I2C_TRANSAC_LEN]

start_xfer:
    dsb sy
    mov w10, #1
    str w10, [x9, #I2C_START]

    mov w11, #I2C_POLL_LIMIT
poll_loop:
    ldr w12, [x9, #I2C_INTR_STAT]
    tst w12, #0x06                   // ACKERR / HS_NACKERR
    b.ne ack_err
    tst w12, #0x01                   // TRANSAC_COMP
    b.ne xfer_ok
    subs w11, w11, #1
    b.ne poll_loop
    mov x0, #ETIMEDOUT_I2C
    b xfer_done

ack_err:
    mov w10, #0x07
    str w10, [x9, #I2C_INTR_STAT]
    mov x0, #EIO_ACKERR
    b xfer_done

xfer_ok:
    mov w10, #0x07
    str w10, [x9, #I2C_INTR_STAT]
    mov w11, #0
3:
    cmp w11, w4
    b.hs 4f
    ldr w12, [x9, #I2C_DATA_PORT]
    and w12, w12, #0xFF
    strb w12, [x22, x11]
    add w11, w11, #1
    b 3b
4:
    mov x0, #0
#else
    // QEMU virt host simulation for Synaptics 0x20 read tests
    cmp w19, #SYN_I2C_ADDR
    b.ne qemu_nack
    cbz w4, 5f
    adrp x9, g_touch_mock_id
    add x9, x9, :lo12:g_touch_mock_id
    ldr w10, [x9]
    cbnz w10, 45f
    mov w10, #1                      // Synaptics RMI4 Mfr ID = 0x01
45:
    strb w10, [x22]
5:
    mov x0, #0
    b xfer_done
qemu_nack:
    mov x0, #EIO_ACKERR
#endif

xfer_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// touch_decode_rmi(w0 = finger_stat, w1 = x_lo, w2 = y_lo, w3 = xy_hi, x4 = out_x, x5 = out_y)
// Decodes Synaptics F11/F12 12-bit coordinates -> out_x/y (bool active in w0).
.global touch_decode_rmi
.type touch_decode_rmi, @function
touch_decode_rmi:
    and w0, w0, #0x03
    cbz w0, 1f
    and w9, w3, #0x0F
    orr w9, w1, w9, lsl #8           // x = (xy_hi & 0xF) << 8 | x_lo
    lsr w10, w3, #4
    and w10, w10, #0x0F
    orr w10, w2, w10, lsl #8         // y = ((xy_hi >> 4) & 0xF) << 8 | y_lo
    str w9, [x4]
    str w10, [x5]
    adrp x11, g_touch_last_x
    add x11, x11, :lo12:g_touch_last_x
    str w9, [x11]
    adrp x11, g_touch_last_y
    add x11, x11, :lo12:g_touch_last_y
    str w10, [x11]
    mov w0, #1
1:
    ret

// touch_probe() -> prints Synaptics DSX I2C2@0x11009000 probe result safely
.global touch_probe
.type touch_probe, @function
touch_probe:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    sub sp, sp, #16

    bl i2c2_init

    // Select page 0x00 (write [0xFF, 0x00]) then read reg 0x01 (F01 Query Mfr ID)
    mov w9, #0x00FF
    strh w9, [sp, #0]
    mov w0, #SYN_I2C_ADDR
    add x1, sp, #0
    mov w2, #2
    mov x3, #0
    mov w4, #0
    bl i2c2_write_read

    mov w9, #0x01
    strb w9, [sp, #0]
    mov w0, #SYN_I2C_ADDR
    add x1, sp, #0
    mov w2, #1
    add x3, sp, #4
    mov w4, #1
    bl i2c2_write_read
    adrp x9, g_i2c_probe_rc
    add x9, x9, :lo12:g_i2c_probe_rc
    str x0, [x9]

    cbnz x0, probe_err
    adr x0, msg_tp_ok
    bl uart_puts
    ldrb w0, [sp, #4]
    bl uart_puthex
    adr x0, msg_tp_crlf
    bl uart_puts
    b probe_done

probe_err:
    mov x19, x0
    adr x0, msg_tp_err
    bl uart_puts
    mov x0, x19
    bl uart_puthex
    adr x0, msg_tp_crlf
    bl uart_puts

probe_done:
    add sp, sp, #16
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_tp_ok:   .asciz "touch: I2C2 0x20 mfr_id=0x"
msg_tp_err:  .asciz "touch: I2C2 0x20 rc=0x"
msg_tp_crlf: .asciz "\r\n"
