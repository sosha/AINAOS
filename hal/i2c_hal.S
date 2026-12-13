// hal/i2c_hal.S — Bounded MT6795 I2C driver (5 buses) + Synaptics DSX touch (#44, #45).
//
// Register map: MT65xx v1 (upstream i2c-mt65xx.c mt_i2c_regs_v1), which the
// MT6795 vendor controller follows:
//   DATA_PORT 0x00  SLAVE_ADDR 0x04  INTR_MASK 0x08  INTR_STAT 0x0C
//   CONTROL   0x10  TRANSFER_LEN 0x14  TRANSAC_LEN 0x18  DELAY_LEN 0x1C
//   TIMING    0x20  START        0x24  EXT_CONF    0x28  FIFO_ADDR_CLR 0x38
//   IO_CONFIG 0x40  HS           0x48  SOFTRESET   0x50
// CONTROL bits: RS=0x02 CLK_EXT_EN=0x08 DIR_CHANGE=0x10 ACKERR_DET_EN=0x20.
// INTR_STAT bits: TRANSAC_COMP=0x01 ACKERR=0x02 HS_NACKERR=0x04 ARB_LOST=0x08.
// Combined write+read uses the WRRD mode the vendor (auto_restart=0) path
// uses: CONTROL=DIR_CHANGE|RS, TRANSFER_LEN=wr|(rd<<8), TRANSAC_LEN=2,
// START=TRANSAC_START. Transfers are PIO through the DATA_PORT FIFO, so
// wr_len and rd_len are capped at 8 (FIFO depth); every poll is bounded and
// a timeout/ACK error soft-resets and re-initialises the bus (recovery
// without a reboot, #44 acceptance) instead of stalling.
//
// Bus bases from stock /proc/iomem (docs/hardware/stock-runtime.md):
// I2C0 0x11007000, I2C1 0x11008000, I2C2 0x11009000 (touch, slave 0x20),
// I2C3 0x11010000, I2C4 0x11011000.
//
// QEMU (PLATFORM_MT6795 unset): no MLIO block exists on virt, so transfers
// are served by a scripted mock: the stock device map (i2c-devices.txt)
// ACKs, and slave 0x20 exposes an RMI4-ish regfile (F01 query regs + an
// injectable F11-style touch packet at reg 0x12) for deterministic tests,
// mirroring the kpd_inject pattern in hal/kpd_hal.S.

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
.equ I2C_EXT_CONF,      0x28
.equ I2C_FIFO_STAT,     0x30
.equ I2C_FIFO_ADDR_CLR, 0x38
.equ I2C_IO_CONFIG,     0x40
.equ I2C_HS,            0x48
.equ I2C_SOFTRESET,     0x50

.equ I2C_CTRL_BASE,     0x28              // ACKERR_DET_EN | CLK_EXT_EN (PIO, no DMA_EN)
.equ I2C_CTRL_WRRD,     0x3A              // base | DIR_CHANGE | RS
.equ I2C_INTR_ERR,      0x0E              // ACKERR | HS_NACKERR | ARB_LOST
.equ I2C_INTR_ALL,      0x0F
.equ I2C_POLL_LIMIT,    0xFFFF
.equ I2C_FIFO_MAX,      8
.equ ETIMEDOUT_I2C,     -110
.equ EIO_ACKERR,        -121
.equ EINVAL_I2C,        -22

.equ SYN_I2C_ADDR,      0x20
.equ SYN_I2C_BUS,       2
.equ TOUCH_F11_REG,     0x12              // F11 data reg (mock; PDT-derived on device later)
.equ TOUCH_PKT_LEN,     8                 // status2 + finger0(5) + pad

.section .bss
.balign 8
.global g_i2c_probe_rc
g_i2c_probe_rc:     .zero 8
.global g_i2c_recover_count
g_i2c_recover_count: .zero 8               // soft-reset recoveries performed (#44)
.global g_i2c_last_stat
g_i2c_last_stat:    .zero 8               // INTR_STAT at last xfer timeout/error (diag)
.global g_i2c_last_fifo
g_i2c_last_fifo:    .zero 8               // FIFO_STAT at last xfer timeout/error (diag)
.global g_pwrap_fsm
g_pwrap_fsm:        .zero 8
.global g_pwrap_rdata
g_pwrap_rdata:      .zero 8
.global g_i2c_scan_count
g_i2c_scan_count:   .zero 8
.global g_touch_last_x
g_touch_last_x:     .zero 4
.global g_touch_last_y
g_touch_last_y:     .zero 4
.global g_touch_mock_id
g_touch_mock_id:    .zero 4               // QEMU: F01 Query0 mfr id (0 -> 0x01 Synaptics)
.global g_touch_mock_page
g_touch_mock_page:  .zero 4               // QEMU: last RMI4 page selected via reg 0xFF
.global g_touch_poll_rc
g_touch_poll_rc:    .zero 8
.global g_touch_mock_packet
g_touch_mock_packet: .zero 32             // QEMU: F11 packet bytes served from reg 0x12
g_i2c_mock_reg:     .zero 4
g_i2c_last_bus:     .zero 4

.section .data
.balign 4
.global g_touch_addr
g_touch_addr:       .word 0x20              // DSX slave addr (scan may update, MT6795)
.global g_touch_timing
g_touch_timing:     .word 0x051A            // I2C TIMING reg value (scan may update)

.section .text
.align 4

// i2c_bus_base(w0 = bus 0..4) -> x0 = MMIO base or 0
.global i2c_bus_base
.type i2c_bus_base, @function
i2c_bus_base:
    cmp w0, #5
    b.hs 1f
    adr x9, i2c_bus_bases
    ldr w0, [x9, x0, lsl #2]
    ret
1:
    mov x0, #0
    ret

// i2c_init(w0 = bus) -> x0 = 0 (or -22 for a bad bus)
// MT6795: upstream mtk_i2c_init_hw sequence (PIO flavour): clear START,
// writeback-clear INTR_STAT, SOFT_RST, open-drain IO_CONFIG, TIMING for
// ~100 kHz at a 26 MHz source (sample_cnt=5, step_cnt=26 -> 0x051A), HS
// default, EXT_CONF standard-mode start condition 0x8001, CONTROL base.
// Clobbers only x0,x9-x12 (and udelay's own caller-saved set).
.global i2c_init
.type i2c_init, @function
i2c_init:
    cmp w0, #5
    b.hs 9f
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov w19, w0
    adrp x9, g_i2c_last_bus
    add x9, x9, :lo12:g_i2c_last_bus
    str w19, [x9]
#ifdef PLATFORM_MT6795
    mov w0, w19
    bl i2c_bus_base
    mov x19, x0                           // base (callee-saved across udelay)
    // Ungate this bus clock: MT_CG_PERI_I2Cx = PERI bits 23..27 (mt_clkmgr.h),
    // PERI_PDN0_CLR @0x10003010 write-mask = ungate. A gated controller never
    // completes a transfer (polls time out, e.g. touch rc=-110 on I2C2).
    movz x11, #0x3010
    movk x11, #0x1000, lsl #16            // 0x10003010 PERI_PDN0_CLR
    mov w10, #1
    adrp x12, g_i2c_last_bus              // bus id saved at i2c_init entry (w19 = base here)
    add x12, x12, :lo12:g_i2c_last_bus
    ldr w12, [x12]
    add w12, w12, #23                     // PERI bit for bus 0..4
    lsl w10, w10, w12
    str w10, [x11]
    dsb sy
    mov w10, #0
    str w10, [x19, #I2C_START]            // CHN_CLR_FLAG
    ldr w10, [x19, #I2C_INTR_STAT]
    str w10, [x19, #I2C_INTR_STAT]        // writeback clears latched status
    mov w10, #1
    str w10, [x19, #I2C_SOFTRESET]        // SOFT_RST
    dsb sy
    mov x0, #50
    bl udelay
    mov w10, #3
    str w10, [x19, #I2C_IO_CONFIG]        // open-drain
    adrp x10, g_touch_timing
    add x10, x10, :lo12:g_touch_timing
    ldr w10, [x10]
    cbz w10, 1f
    b 2f
1:  mov w10, #0x051A
2:  str w10, [x19, #I2C_TIMING]
    mov w10, #0
    str w10, [x19, #I2C_HS]               // HS disabled (stock non-HS: HS bit0=0, mt6795 i2c.c)
    mov w10, #0x8001
    str w10, [x19, #I2C_EXT_CONF]         // standard-mode start condition
    mov w10, #I2C_CTRL_BASE
    str w10, [x19, #I2C_CONTROL]
    mov w10, #2
    str w10, [x19, #I2C_DELAY_LEN]
    mov w10, #0
    str w10, [x19, #I2C_INTR_MASK]        // polling mode
    dsb sy
#endif
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    mov x0, #0
    ret
9:
    mov x0, #EINVAL_I2C
    ret

// i2c2_init() — backwards-compatible wrapper (touch bus)
.global i2c2_init
.type i2c2_init, @function
i2c2_init:
    mov w0, #SYN_I2C_BUS
    b i2c_init

// i2c_recover(w0 = bus) — soft-reset + re-init the controller; bumping
// g_i2c_recover_count. Safe to call after a timeout or bus wedge (#44).
.global i2c_recover
.type i2c_recover, @function
i2c_recover:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w19, w0
    adrp x9, g_i2c_recover_count
    add x9, x9, :lo12:g_i2c_recover_count
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
#ifdef PLATFORM_MT6795
    mov w0, w19
    bl i2c_bus_base
    cbz x0, 1f
    mov w10, #1
    str w10, [x0, #I2C_SOFTRESET]
    mov w10, #0
    str w10, [x0, #I2C_START]
    dsb sy
1:
#endif
    mov w0, w19
    bl i2c_init
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// i2c_xfer(w0 = bus, w1 = addr7, x2 = wr_buf, x3 = wr_len,
//          x4 = rd_buf, x5 = rd_len) -> x0 = 0 or -errno
// wr_len/rd_len must each be <= I2C_FIFO_MAX (PIO FIFO depth); one of them
// may be 0 (pure write / pure read). A NULL buffer with a nonzero length
// is -22.
.global i2c_xfer
.type i2c_xfer, @function
i2c_xfer:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov w19, w0                           // bus
    mov w20, w1                           // addr7
    mov x21, x2                           // wr buf
    mov x22, x3                           // wr len
    mov x23, x4                           // rd buf
    mov x24, x5                           // rd len

    cmp w19, #5
    b.hs xfer_einval
    cmp x22, #I2C_FIFO_MAX
    b.hi xfer_einval
    cmp x24, #I2C_FIFO_MAX
    b.hi xfer_einval
    cbz x22, 1f
    cbz x21, xfer_einval
1:
    cbz x24, 2f
    cbz x23, xfer_einval
2:
#ifdef PLATFORM_MT6795
    mov w0, w19
    bl i2c_bus_base
    mov x25, x0                           // base
    mov w10, #1
    str w10, [x25, #I2C_FIFO_ADDR_CLR]
    mov w10, #I2C_INTR_ALL
    str w10, [x25, #I2C_INTR_STAT]        // clear latched status
    mov w10, #0
    str w10, [x25, #I2C_INTR_MASK]

    mov w11, #0                           // push write bytes into FIFO
3:
    cmp x11, x22
    b.hs 4f
    ldrb w12, [x21, x11]
    str w12, [x25, #I2C_DATA_PORT]
    add w11, w11, #1
    b 3b
4:
    lsl w10, w20, #1
    str w10, [x25, #I2C_SLAVE_ADDR]

    cbz x24, wr_only
    mov w10, #I2C_CTRL_WRRD               // combined WRRD
    str w10, [x25, #I2C_CONTROL]
    lsl w10, w24, #8
    orr w10, w10, w22
    str w10, [x25, #I2C_TRANSFER_LEN]
    mov w10, #2
    str w10, [x25, #I2C_TRANSAC_LEN]
    b start_xfer
wr_only:
    mov w10, #I2C_CTRL_BASE
    str w10, [x25, #I2C_CONTROL]
    str w22, [x25, #I2C_TRANSFER_LEN]
    mov w10, #1
    str w10, [x25, #I2C_TRANSAC_LEN]
start_xfer:
    dsb sy
    mov w10, #1                           // TRANSAC_START
    str w10, [x25, #I2C_START]

    mov w26, #0                           // error bits seen
    mov w11, #I2C_POLL_LIMIT
poll_loop:
    ldr w12, [x25, #I2C_INTR_STAT]
    tst w12, #I2C_INTR_ERR
    b.eq 5f
    orr w26, w26, #1                      // ACK error precedes COMP; latch it
5:
    tst w12, #1
    b.ne xfer_comp
    subs w11, w11, #1
    b.ne poll_loop
    // Timeout: latch INTR_STAT (w12) + FIFO_STAT for the diag print, then recover.
    stp x29, x30, [sp, #-16]!
    adrp x9, g_i2c_last_stat
    add x9, x9, :lo12:g_i2c_last_stat
    str x12, [x9]
    ldr x12, [x25, #I2C_FIFO_STAT]
    adrp x9, g_i2c_last_fifo
    add x9, x9, :lo12:g_i2c_last_fifo
    str x12, [x9]
    ldp x29, x30, [sp], #16
    mov w10, #I2C_INTR_ALL
    str w10, [x25, #I2C_INTR_STAT]
    mov w0, w19
    bl i2c_recover                        // stuck bus: recover, never hang
    mov x0, #ETIMEDOUT_I2C
    b xfer_done
xfer_comp:
    mov w10, #I2C_INTR_ALL
    str w10, [x25, #I2C_INTR_STAT]
    cbz w26, 6f
    mov w0, w19
    bl i2c_recover
    mov x0, #EIO_ACKERR
    b xfer_done
6:
    mov w11, #0                           // drain read bytes from FIFO
7:
    cmp x11, x24
    b.hs 8f
    ldr w12, [x25, #I2C_DATA_PORT]
    and w12, w12, #0xFF
    strb w12, [x23, x11]
    add w11, w11, #1
    b 7b
8:
    mov x0, #0
#else
    // QEMU mock: stock device map ACKs; slave 0x20 gets the RMI4 regfile.
    mov w0, w19
    bl mock_present                       // w0 = 1 if addr present on bus
    cbz w0, xfer_enack
    cbz x22, 3f
    ldrb w10, [x21]                       // first wr byte = register address
    adrp x9, g_i2c_mock_reg
    add x9, x9, :lo12:g_i2c_mock_reg
    str w10, [x9]
    cmp x22, #2
    b.lo 3f
    cmp w10, #0xFF                        // RMI4 page select [0xFF, page]
    b.ne 3f
    ldrb w10, [x21, #1]
    adrp x9, g_touch_mock_page
    add x9, x9, :lo12:g_touch_mock_page
    str w10, [x9]
3:
    cbz x24, xfer_ok_qemu
    adrp x9, g_i2c_mock_reg
    add x9, x9, :lo12:g_i2c_mock_reg
    ldr w10, [x9]                         // reg base
    mov w11, #0                           // i
4:
    cmp w11, w24
    b.hs xfer_ok_qemu
    add w12, w10, w11                     // reg = base + i
    mov x26, x23
    add x26, x26, x11                     // dst ptr (x23 kept for loop)
    bl mock_reg_byte                      // w0 = byte for reg w12 (w20=addr,w19=bus)
    strb w0, [x26]
    add w11, w11, #1
    b 4b
xfer_ok_qemu:
    mov x0, #0
    b xfer_done
xfer_enack:
    mov x0, #EIO_ACKERR
#endif
    b xfer_done

xfer_einval:
    mov x0, #EINVAL_I2C
xfer_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

#ifndef PLATFORM_MT6795
// mock_present(w0 = bus) -> w0 = 1 if w20 (addr7) is in the stock map.
// Clobbers x9-x11 only; preserves x19-x26.
.type mock_present, @function
mock_present:
    cmp w20, #64
    b.lo 1f
    adr x9, i2c_mock_hi
    ldr x10, [x9, x0, lsl #3]
    sub w11, w20, #64
    lsr x10, x10, x11
    and w0, w10, #1
    ret
1:
    adr x9, i2c_mock_lo
    ldr x10, [x9, x0, lsl #3]
    lsr x10, x10, x20
    and w0, w10, #1
    ret

// mock_reg_byte(w12 = reg) -> w0 = byte. Synaptics (bus2/0x20) regfile:
//   0x01      F01 Query0 manufacturer id (g_touch_mock_id, 0 -> 0x01)
//   0x02..0x0B F01 product id "DSX-MOCK\0\0"
//   0x12..    injected F11 packet (g_touch_mock_packet)
// Other slaves are delegated to charger_mock_reg_byte() (hal/charger_hal.S)
// and read back 0x00 when no device mock claims them. Clobbers x9-x13.
.type mock_reg_byte, @function
mock_reg_byte:
    cmp w19, #SYN_I2C_BUS
    b.ne 9f
    cmp w20, #SYN_I2C_ADDR
    b.ne 9f
    cmp w12, #1
    b.ne 2f
    adrp x9, g_touch_mock_id
    add x9, x9, :lo12:g_touch_mock_id
    ldr w0, [x9]
    cbnz w0, 1f
    mov w0, #1
1:
    ret
2:
    cmp w12, #2
    b.lo 9f
    cmp w12, #11
    b.hi 3f
    adr x9, touch_mock_prod
    sub w11, w12, #2
    ldrb w0, [x9, x11]
    ret
3:
    cmp w12, #TOUCH_F11_REG
    b.lo 9f
    sub w11, w12, #TOUCH_F11_REG
    cmp w11, #32
    b.hs 9f
    adrp x9, g_touch_mock_packet
    add x9, x9, :lo12:g_touch_mock_packet
    ldrb w0, [x9, x11]
    ret
9:
    // Not the touch slave: device-specific mocks (hal/charger_hal.S) serve
    // their own registers; a slave nobody models reads back 0.
    mov w0, w19                      // bus
    mov w1, w20                      // addr7
    mov w2, w12                      // reg
    b charger_mock_reg_byte
#endif

// i2c2_write_read(w0 = addr7, x1 = wr_buf, w2 = wr_len, x3 = rd_buf,
//                 w4 = rd_len) -> x0 = 0 or -errno  (compat wrapper)
.global i2c2_write_read
.type i2c2_write_read, @function
i2c2_write_read:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, xzr, [sp, #-16]!
    mov w19, w0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov w23, w4
    mov w0, #SYN_I2C_BUS
    mov w1, w19
    mov x2, x20
    mov x3, x21
    mov x4, x22
    mov x5, x23
    bl i2c_xfer
    ldp x23, xzr, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// i2c_scan(w0 = bus) -> x0 = count of ACKing slaves. Prints one line per
// device: "i2c<bus> addr=0x<hex2>\r\n" (issue #44: `i2c scan` command).
// Probes 0x08..0x7F with a 1-byte write of register 0x00 (address-phase
// ACK only, no data read), the standard passive scan.
.global i2c_scan
.type i2c_scan, @function
i2c_scan:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    sub sp, sp, #16                       // sp+0 wr byte, sp+8 scratch

    mov w19, w0                           // bus
    cmp w19, #5
    b.hs scan_bad
    mov w0, w19
    bl i2c_init

    adr x0, msg_i2c_scan_hdr
    bl uart_puts
    add w1, w19, #'0'                 // uart_putc takes the char in w1
    bl uart_putc
    adr x0, msg_crlf_i2c
    bl uart_puts

    mov w21, #0                           // found count
    mov w20, #8                           // addr
scan_loop:
    cmp w20, #0x80                    // 0x08..0x7F (stock map includes 0x7F)
    b.hs scan_done
    mov w9, #0
    strb w9, [sp, #0]
    mov w0, w19
    mov w1, w20
    add x2, sp, #0
    mov x3, #1
    mov x4, #0
    mov x5, #0
    // x4/x5 must be zero-length; buffers may be NULL then (xfer allows)
    bl i2c_xfer
    cbnz x0, scan_next
    add w21, w21, #1
    adr x0, msg_i2c_scan_dev
    bl uart_puts
    add w1, w19, #'0'
    bl uart_putc
    adr x0, msg_i2c_scan_addr
    bl uart_puts
    adr x22, hex_digits               // callee-saved across uart_putc
    mov w9, w20
    lsr x23, x9, #4                   // hi nibble in callee-saved regs:
    and x23, x23, #0xF                // uart_putc clobbers x9-x15
    and x24, x9, #0xF
    ldrb w1, [x22, x23]
    bl uart_putc
    ldrb w1, [x22, x24]
    bl uart_putc
    adr x0, msg_crlf_i2c
    bl uart_puts
scan_next:
    add w20, w20, #1
    b scan_loop
scan_done:
    adr x9, g_i2c_scan_count
    add x9, x9, :lo12:g_i2c_scan_count
    str x21, [x9]
    mov x0, x21
    b scan_ret
scan_bad:
    mov x0, #0
scan_ret:
    add sp, sp, #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// touch_decode_rmi(w0 = finger_stat, w1 = x_lo, w2 = y_lo, w3 = xy_hi,
//                  x4 = out_x, x5 = out_y) -> w0 = 1 if finger 0 active.
// F11-style 12-bit coords: x = ((xy_hi & 0xF) << 8) | x_lo,
// y = (((xy_hi >> 4) & 0xF) << 8) | y_lo, clamped to the panel
// 0..1439 / 0..2559 (stock ABS_MT_POSITION_X/Y maxima, #5).
.global touch_decode_rmi
.type touch_decode_rmi, @function
touch_decode_rmi:
    tst w0, #1
    b.eq 1f
    and w9, w3, #0x0F
    orr w9, w1, w9, lsl #8
    cmp w9, #1439
    b.ls 2f
    mov w9, #1439
2:
    lsr w10, w3, #4
    and w10, w10, #0x0F
    orr w10, w2, w10, lsl #8
    cmp w10, #2559
    b.ls 3f
    mov w10, #2559
3:
    str w9, [x4]
    str w10, [x5]
    adrp x11, g_touch_last_x
    add x11, x11, :lo12:g_touch_last_x
    str w9, [x11]
    adrp x11, g_touch_last_y
    add x11, x11, :lo12:g_touch_last_y
    str w10, [x11]
    mov w0, #1
    ret
1:
    ret

// touch_inject(w0 = finger0_active(0/1), w1 = x_lo, w2 = y_lo,
//              w3 = xy_hi) — QEMU/test packet injector: fills the F11
// mock packet [status0, status1, x_lo, y_lo, xy_hi, wx, wy, z] served
// by touch_poll. Harmless on MT6795 (mock regs unused there).
.global touch_inject
.type touch_inject, @function
touch_inject:
    adrp x9, g_touch_mock_packet
    add x9, x9, :lo12:g_touch_mock_packet
    and w0, w0, #1
    strb w0, [x9, #0]
    strb wzr, [x9, #1]
    strb w1, [x9, #2]
    strb w2, [x9, #3]
    strb w3, [x9, #4]
    strb wzr, [x9, #5]
    strb wzr, [x9, #6]
    strb wzr, [x9, #7]
    mov x0, #0
    ret

// touch_poll() -> x0 = 1 if finger 0 is down (coords in g_touch_last_x/y),
// else 0. Bus errors return 0 and stash the errno in g_touch_poll_rc.
// Reads TOUCH_F11_REG on DSX slave 0x20: 2 status bytes + finger0 record.
.global touch_poll
.type touch_poll, @function
touch_poll:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    sub sp, sp, #32                       // +0 wr reg, +4 packet(8), +16 out_x, +20 out_y

    mov w9, #TOUCH_F11_REG
    strb w9, [sp, #0]
    mov w0, #SYN_I2C_BUS
    mov w1, #SYN_I2C_ADDR
    add x2, sp, #0
    mov x3, #1
    add x4, sp, #4
    mov x5, #TOUCH_PKT_LEN
    bl i2c_xfer
    adrp x9, g_touch_poll_rc
    add x9, x9, :lo12:g_touch_poll_rc
    str x0, [x9]
    cbnz x0, poll_none

    ldrb w19, [sp, #4]                    // finger status byte 0
    tst w19, #1
    b.eq poll_none
    ldrb w1, [sp, #6]                     // packet[2] = finger0 x_lo
    ldrb w2, [sp, #7]                     // packet[3] = finger0 y_lo
    ldrb w3, [sp, #8]                     // packet[4] = finger0 xy_hi
    mov w0, #1
    add x4, sp, #16
    add x5, sp, #20
    bl touch_decode_rmi                   // w0 = 1: finger down
poll_done:
    add sp, sp, #32
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret
poll_none:
    mov x0, #0
    b poll_done

// touch_probe() -> probe DSX on I2C2/0x20: select RMI4 page 0, read F01
// Query0 (manufacturer id, expect 0x01 Synaptics) and Query1..10 product
// id. Prints the historic first line; the product line follows.
.global touch_probe
.type touch_probe, @function
#ifdef PLATFORM_MT6795
// ---- PWRAP WACS2 diag + LDO_VGP1 enable attempt (#45 touch power) ----
// PMIC_WRAP @0x1000D000: WACS2_CMD +0xA0, RDATA +0xA4, VLDCLR +0xA8
// [drivers/misc/mediatek/pmic_wrap/mt6795/pwrap_hal.{c,h}].
// CMD = (write<<31)|((adr>>1)<<16)|wdata; RDATA FSM bits16-18
// (6 = wait-vldclr), SYNC_IDLE bit20, INIT_DONE2 bit21.
// MT6331 regs [mach/mt6795/include/mach/upmu_hw.h]: HWCID@0x0100,
// EN_STATUS1@0x0112 (VGP1 status = bit4), VGP1 RG_EN = CON0 bit10.
// VGP1_CON0 address candidates: 0x03D4 (LDO gap order) and 0x053E
// (SYSLDO_CON17); each try is verified via EN_STATUS1 bit4.
.equ PWRAP_BASE,        0x1000D000
.equ PWRAP_WACS2_CMD,   0xA0
.equ PWRAP_WACS2_RDATA, 0xA4
.equ PWRAP_WACS2_VLDCLR, 0xA8

// pwrap_wait_idle(x0=base) -> x0 = 0 ok, -1 timeout.
pwrap_wait_idle:
    mov x9, x0
    mov w10, #0x10000
1:  ldr w11, [x9, #PWRAP_WACS2_RDATA]
    ubfx w12, w11, #16, #3
    cbnz w12, 2f
    tst w11, #0x100000
    b.eq 2f
    tst w11, #0x200000
    b.ne 3f
2:  subs w10, w10, #1
    b.ne 1b
    mov x0, #-1
    ret
3:  mov x0, #0
    ret

// pwrap_read16(x0=pmic byte adr) -> x0 = data or -1.
pwrap_read16:
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    movz x9, #0xD000
    movk x9, #0x1000, lsl #16        // PMIC_WRAP_BASE 0x1000D000 (truncation-safe)
    mov x19, x0                      // adr (x10 is wait_idle's counter!)
    mov x0, x9
    bl pwrap_wait_idle
    cbnz x0, pr_fail
    mov x11, x19
    lsr x11, x11, #1
    lsl x11, x11, #16
    str w11, [x9, #PWRAP_WACS2_CMD]
    mov w10, #0x10000
pr_wv:
    ldr w11, [x9, #PWRAP_WACS2_RDATA]
    ubfx w12, w11, #16, #3
    stp x29, x30, [sp, #-16]!
    adrp x13, g_pwrap_fsm
    add x13, x13, :lo12:g_pwrap_fsm
    str x12, [x13]
    adrp x13, g_pwrap_rdata
    add x13, x13, :lo12:g_pwrap_rdata
    str x11, [x13]
    ldp x29, x30, [sp], #16
    cmp w12, #6
    b.eq pr_ok
    subs w10, w10, #1
    b.ne pr_wv
    b pr_fail
pr_ok:
    mov x0, x11
    and x0, x0, #0xFFFF
    mov w10, #1
    str w10, [x9, #PWRAP_WACS2_VLDCLR]
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
pr_fail:
    mov x0, #-1
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// pwrap_write16(x0=adr, x1=data) -> x0 = 0 ok, -1 timeout.
pwrap_write16:
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    movz x9, #0xD000
    movk x9, #0x1000, lsl #16        // PMIC_WRAP_BASE 0x1000D000 (truncation-safe)
    mov x19, x0                      // adr
    mov x20, x1                      // wdata
    mov x0, x9
    bl pwrap_wait_idle
    cbnz x0, pw_fail
    mov x12, x19
    lsr x12, x12, #1
    lsl x12, x12, #16
    movz w13, #0x8000, lsl #16
    orr x12, x12, x13
    orr x12, x12, x20
    str w12, [x9, #PWRAP_WACS2_CMD]
    mov x0, xzr
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
pw_fail:
    mov x0, #-1
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// touch_vgp1_enable() -> x0 = 1 if EN_STATUS1.VGP1 ends set, else 0.
touch_vgp1_enable:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    // HWCID (retry x3: first PWRAP transaction after boot can time out)
    mov x21, #3
tve_hwcid:
    mov x0, #0x0100
    bl pwrap_read16
    mov x19, x0
    cmn x19, #1
    b.ne 1f
    subs x21, x21, #1
    b.ne tve_hwcid
1:  adr x0, msg_hwcid_pre
    bl uart_puts
    mov x0, x19
    bl uart_puthex_min
    adr x0, msg_tp_crlf
    bl uart_puts
    mov x21, #0                           // candidate idx: 0=0x53E, 1=0x3D4
tve_loop:
    adr x10, tve_cands
    ldr x20, [x10, x21, lsl #3]           // candidate CON0 addr (table reordered)
    mov x0, x20
    bl pwrap_read16
    mov x22, x0                           // old CON0 value
    adr x0, msg_vgp1_try
    bl uart_puts
    mov x0, x20
    bl uart_puthex_min
    adr x0, msg_vgp1_val
    bl uart_puts
    mov x0, x22
    bl uart_puthex_min
    adr x0, msg_tp_crlf
    bl uart_puts
    cmn x22, #1
    b.eq tve_next                         // read failed: skip write
    orr x22, x22, #0x400                  // RG_VGP1_EN bit10
    mov x0, x20
    mov x1, x22
    bl pwrap_write16
    mov x0, #5000
    bl udelay
    mov x0, #0x0112
    bl pwrap_read16
    mov x19, x0
    adr x0, msg_enstat_pre
    bl uart_puts
    mov x0, x19
    bl uart_puthex_min
    adr x0, msg_tp_crlf
    bl uart_puts
    tst x19, #0x10
    b.ne tve_on
tve_next:
    add x21, x21, #1
    cmp x21, #2
    b.lo tve_loop
    mov x0, xzr
    b tve_ret
tve_on:
    mov x0, #1
tve_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

#endif

#ifdef PLATFORM_MT6795
// touch_pinmux_scan() -> x0 = mode found (1..7) or 0 if all timed out.
// GPIO mode[20] @0x10005740 (GPIO base 0x10005000 + 0x600 + 20*16, VAL_REGS
// stride 16): pin102 field bits[8:6], pin103 bits[11:9] (3 bits/pin,
// mt_gpio_base.c). LK leaves both at mode 0 (REGDUMP-swept 0x0), so the
// SCL2/SDA2 pins are plain GPIO and the controller talks to nothing.
// Scan finds the I2C2 function empirically in one boot: correct mode
// yields ACK (rc=0) or ACKERR (-121); wrong modes time out (-110).
// touch_vgp1_vosel_scan() -> x0 = 1 if a combo ACKed, else 0.
// VGP1 CON1 candidates: 0x056A (DIGLDO_CON17, mirrors SYSLDO_CON17) and
// 0x03E0 (LDO gap order). VOSEL = bits[6:4] (upmu_hw.h MT6331 RG_VGP1_*).
// Android reports VGP1 at 3000 mV; LK-left VOSEL may be at a low default.
touch_vgp1_vosel_scan:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    sub sp, sp, #32                       // +0 cand addr, +8 orig CON1, +16 wr buf
    mov x21, #0                           // cand idx
tv_loop:
    adr x10, tve_cands2
    ldr x20, [x10, x21, lsl #3]
    str x20, [sp, #0]
    mov x0, x20
    bl pwrap_read16
    str x0, [sp, #8]                      // orig CON1 (keep other bits)
    adr x0, msg_tvscan_pre
    bl uart_puts
    mov x0, x20
    bl uart_puthex_min
    adr x0, msg_vgp1_val
    bl uart_puts
    ldr x0, [sp, #8]
    bl uart_puthex_min
    adr x0, msg_tp_crlf
    bl uart_puts
    cmn x0, #1
    b.eq tv_next_cand
    mov x22, #0                           // vosel
tv_vloop:
    ldr x0, [sp, #8]
    mov x11, #7
    lsl x11, x11, #4
    bic x0, x0, x11
    mov x11, x22
    lsl x11, x11, #4
    orr x0, x0, x11
    mov x1, x0
    ldr x0, [sp, #0]
    bl pwrap_write16
    mov x0, #3000
    bl udelay
    bl i2c2_init
    mov w9, #0xFF
    strb w9, [sp, #16]
    mov w9, wzr
    strb w9, [sp, #17]
    adrp x9, g_touch_addr
    add x9, x9, :lo12:g_touch_addr
    ldr w0, [x9]
    add x1, sp, #16
    mov w2, #2
    mov x3, xzr
    mov w4, wzr
    bl i2c2_write_read
    mov x19, x0
    adr x0, msg_tvscan_mid
    bl uart_puts
    mov x0, x22
    bl uart_putdec
    adr x0, msg_tscan_mid2
    bl uart_puts
    mov x0, x19
    bl uart_puthex_min
    adr x0, msg_tp_crlf
    bl uart_puts
    cbz x19, tv_found
    add x22, x22, #1
    cmp x22, #8
    b.lo tv_vloop
tv_next_cand:
    add x21, x21, #1
    cmp x21, #2
    b.lo tv_loop
    mov x0, xzr
    b tv_ret
tv_found:
    mov x0, #1
tv_ret:
    add sp, sp, #32
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// touch_reset_pulse() - dump GPIO56 state, pulse DSX reset low->high.
// GPIO_CTP_RST_PIN=GPIO56 in the only cust_gpio_usage.h in the BLU kernel
// source (included by gionee6795_lwt_l1 board.c); stock s3528 sequence:
// VGP1 on, reset pin OUT=1 (deassert, active-low), delay. GPIO regs:
// base 0x10005000, dir +0x000, dout +0x400, din +0x500 (pos=pin/32,
// 16B stride), mode +0x600 (pos=pin/5, 3 bits/pin) [mt_gpio_base.h/.c].
touch_reset_pulse:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    movz x19, #0x5000
    movk x19, #0x1000, lsl #16        // GPIO base 0x10005000
    // print DIR/DOUT/DIN words for pos1 (pins 32..63) + MODE reg pos11 raw
    adr x0, msg_rst_pre
    bl uart_puts
    add x0, x19, #0x10                // dir[1]
    ldr x0, [x0]
    bl uart_puthex_min
    adr x0, msg_rst_mid
    bl uart_puts
    add x0, x19, #0x410               // dout[1]
    ldr x0, [x0]
    bl uart_puthex_min
    adr x0, msg_rst_mid2
    bl uart_puts
    add x0, x19, #0x510               // din[1]
    ldr x0, [x0]
    bl uart_puthex_min
    adr x0, msg_tp_crlf
    bl uart_puts
    // mode[11] field for pin56: reg 0x100056B0, shift 3
    movz x10, #0x56B0
    movk x10, #0x1000, lsl #16
    ldr w11, [x10]
    ubfx w11, w11, #3, #3
    mov x20, x11                      // save mode (x19=base)
    // set mode=0 (GPIO), dir=OUT(bit24 of pos1), out=0 (assert)
    ldr w11, [x10]
    mov w12, #7
    lsl w12, w12, #3
    bic w11, w11, w12
    str w11, [x10]
    add x11, x19, #0x10
    ldr w12, [x11]
    mov w13, #1
    lsl w13, w13, #24
    orr w12, w12, w13
    str w12, [x11]
    add x11, x19, #0x410
    ldr w12, [x11]
    bic w12, w12, w13
    str w12, [x11]
    dsb sy
    mov x0, #10000
    bl udelay
    // deassert: out=1
    ldr w12, [x11]
    orr w12, w12, w13
    str w12, [x11]
    dsb sy
    mov x0, #50000
    bl udelay
    adr x0, msg_rst_done
    bl uart_puts
    mov x0, x20
    bl uart_puthex_min
    adr x0, msg_tp_crlf
    bl uart_puts
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

touch_i2c_scan:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    sub sp, sp, #16                       // +0 wr buf, +8 addr idx, +12 timing idx
    // Set SCL2/SDA2 pinmux: GPIO102/103 mode 1 (device-verified: mode 1
    // ACKERRs where mode 0 times out; fields in GPIO mode[20] @0x10005740).
    movz x10, #0x5740
    movk x10, #0x1000, lsl #16
    ldr w11, [x10]
    mov w12, #7
    lsl w12, w12, #6
    bic w11, w11, w12
    lsl w12, w12, #3
    bic w11, w11, w12
    movz w12, #1
    lsl w13, w12, #6
    orr w11, w11, w13
    lsl w13, w12, #9
    orr w11, w11, w13
    str w11, [x10]
    dsb sy
    str wzr, [sp, #8]                     // addr idx = 0
    str wzr, [sp, #12]                    // timing idx = 0
ts_next_timing:
    str wzr, [sp, #8]                     // addr idx = 0 (next timing)
ts_loop:
    // timing = {0x051A, 0x073F}[tidx]
    ldr w20, [sp, #12]
    adr x10, ts_timings
    ldr w11, [x10, x20, lsl #2]
    adrp x10, g_touch_timing
    add x10, x10, :lo12:g_touch_timing
    str w11, [x10]
    // addr = {0x20, 0x38, 0x22}[aidx]
    ldr w20, [sp, #8]
    adr x10, ts_addrs
    ldr w20, [x10, x20, lsl #2]
    adrp x10, g_touch_addr
    add x10, x10, :lo12:g_touch_addr
    str w20, [x10]
    bl i2c2_init
    mov w9, #0xFF
    strb w9, [sp, #0]
    mov w9, wzr
    strb w9, [sp, #1]
    mov w0, w20
    mov x1, sp
    mov w2, #2
    mov x3, xzr
    mov w4, wzr
    bl i2c2_write_read
    mov x21, x0                           // rc
    adr x0, msg_tscan_pre
    bl uart_puts
    ldr w0, [sp, #8]
    bl uart_putdec
    adr x0, msg_tscan_mid
    bl uart_puts
    adrp x0, g_touch_addr
    add x0, x0, :lo12:g_touch_addr
    ldr w0, [x0]                          // load addr, not 64-bit (fixes addr=0x51A... bug)
    bl uart_puthex_min
    adr x0, msg_tscan_mid2
    bl uart_puts
    mov x0, x21
    bl uart_puthex_min
    adr x0, msg_tp_crlf
    bl uart_puts
    cbz x21, ts_found                     // ACK only: ACKERR also occurs when bus clocks but slave rejects (timing/reset)
    ldr w20, [sp, #8]
    add w20, w20, #1
    str w20, [sp, #8]
    cmp w20, #3
    b.lo ts_loop
    ldr w20, [sp, #12]
    add w20, w20, #1
    str w20, [sp, #12]
    cmp w20, #2
    b.lo ts_next_timing
    mov x0, #0
    b ts_ret
ts_found:
    mov x0, #1
ts_ret:
    add sp, sp, #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#endif

touch_probe:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    sub sp, sp, #48                       // +0 wr2, +4 mfr, +8 prod(10)->+18 NUL

#ifdef PLATFORM_MT6795
    // Stock s3528: ONLY_S2202_RESET_PIN undefined, no explicit GPIO reset pin.
    // Device verified: VGP1=3000mV works, I2C2/0x20 responds.
    // Set SCL2/SDA2 pinmux to I2C function mode (mode 1) FIRST.
    movz x10, #0x5740
    movk x10, #0x1000, lsl #16            // GPIO mode reg @0x10005740
    ldr w11, [x10]
    mov w12, #7
    lsl w12, w12, #6
    bic w11, w11, w12                       // clear SCL mode bits
    lsl w12, w12, #3
    bic w11, w11, w12                       // clear SDA mode bits (same word)
    movz w12, #1
    lsl w13, w12, #6                        // SCL mode = 1
    orr w11, w11, w13
    lsl w13, w12, #9                        // SDA mode = 1
    orr w11, w11, w13
    str w11, [x10]
    dsb sy

    // Enable VGP1 power rail (via PWRAP), then wait for DSX boot
    bl touch_vgp1_enable
    movz x0, #0xD830
    movk x0, #0x3, lsl #16            // 200ms wait for DSX boot
    bl udelay

    // Probe I2C2/0x20 with correct timing
    bl touch_i2c_scan                  // sets pinmux (redundant now), then probes
    // touch_vgp1_vosel_scan skipped: stock VGP1=3000mV verified working
#endif

    // DSX may need boot time after power-on/reset (s3528 delay_time.booting):
    // retry the page-select probe at 0/250/750/1750 ms before giving up.
    mov w19, #0                           // attempt
tp_retry:
    mov w9, #0xFF
    strb w9, [sp, #0]
    mov w9, #0
    strb w9, [sp, #1]
    adrp x9, g_touch_addr
    add x9, x9, :lo12:g_touch_addr
    ldr w0, [x9]
    add x1, sp, #0
    mov w2, #2
    mov x3, #0
    mov w4, #0
    bl i2c2_write_read
    mov x20, x0                           // rc
    cbz x20, tp_ready
    adr x0, msg_tretry
    bl uart_puts
    mov x0, x19
    bl uart_putdec
    adr x0, msg_tscan_mid2
    bl uart_puts
    mov x0, x20
    bl uart_puthex_min
    adr x0, msg_tp_crlf
    bl uart_puts
    add w19, w19, #1
    cmp w19, #4
    b.hs tp_giveup
    movz x0, #0xD090
    movk x0, #0x3, lsl #16            // 250000 us
    bl udelay
    b tp_retry
tp_giveup:
    mov x0, x20
    b probe_err_save
tp_ready:

    mov w9, #1
    strb w9, [sp, #0]
    adrp x9, g_touch_addr
    add x9, x9, :lo12:g_touch_addr
    ldr w0, [x9]
    add x1, sp, #0
    mov w2, #1
    add x3, sp, #4
    mov w4, #1
    bl i2c2_write_read
    cbnz x0, probe_err_save

    mov w9, #2
    strb w9, [sp, #0]
    adrp x9, g_touch_addr
    add x9, x9, :lo12:g_touch_addr
    ldr w0, [x9]
    add x1, sp, #0
    mov w2, #1
    add x3, sp, #8
    mov w4, #8                            // FIFO-capped: first 8 prod bytes
    bl i2c2_write_read
    mov w20, w0

    mov x0, #0
    adrp x9, g_i2c_probe_rc
    add x9, x9, :lo12:g_i2c_probe_rc
    str x0, [x9]

    adr x0, msg_tp_ok
    bl uart_puts
    ldrb w0, [sp, #4]
    bl uart_puthex
    adr x0, msg_tp_crlf
    bl uart_puts
    cbz w20, probe_prod
    b probe_done
probe_prod:
    mov w9, #0
    strb w9, [sp, #16]
    adr x0, msg_tp_prod
    bl uart_puts
    add x0, sp, #8
    bl uart_puts
    adr x0, msg_tp_crlf
    bl uart_puts
    b probe_done

probe_err_save:
    adrp x9, g_i2c_probe_rc
    add x9, x9, :lo12:g_i2c_probe_rc
    str x0, [x9]
    mov x19, x0
    adr x0, msg_tp_err
    bl uart_puts
    mov x0, x19
    bl uart_puthex
    adr x0, msg_i2c_stat_pre
    bl uart_puts
    adrp x9, g_i2c_last_stat
    add x9, x9, :lo12:g_i2c_last_stat
    ldr x0, [x9]
    bl uart_puthex_min
    adr x0, msg_i2c_fifo_pre
    bl uart_puts
    adrp x9, g_i2c_last_fifo
    add x9, x9, :lo12:g_i2c_last_fifo
    ldr x0, [x9]
    bl uart_puthex_min
    adr x0, msg_tp_crlf
    bl uart_puts
probe_done:
    bl touch_pdt_dump                  // #45: PDT layout to UART + FB console
    add sp, sp, #48
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ---- PDT discovery dump (#45) -------------------------------------------
// Line-builder state (callee-saved, preserved across uart_puts/fb_console_putc
// and i2c2_write_read): x24 = append cursor, x25 = line base, w26 = col count.
// Frame: buf[64] @sp+0, entry[3] @sp+64, wr2 @sp+68; sub sp,#80.
pdt_emit:
    strb wzr, [x24]       // null-terminate line at x24
    stp x30, xzr, [sp, #-16]!   // save LR: uart_puts clobbers x30 (ret must
                                // reach our caller, not the post-bl site)
    mov x0, x25
    bl uart_puts
    ldp x30, xzr, [sp], #16
    mov x24, x25
    mov w26, wzr
    ret

pdt_chr:                    // w0 = ch
    strb w0, [x24]
    add x24, x24, #1
    add w26, w26, #1
    ret

pdt_hex:                    // w0 = byte -> 2 hex chars
    mov w12, w0
    adr x9, hex_digits
    lsr w11, w12, #4
    and w11, w11, #0xF
    ldrb w11, [x9, x11]
    strb w11, [x24]
    and w12, w12, #0xF
    ldrb w12, [x9, x12]
    strb w12, [x24, #1]
    add x24, x24, #2
    add w26, w26, #2
    ret

pdt_str:                    // x0 = cstr
1:  ldrb w1, [x0]
    cbz w1, 2f
    strb w1, [x24]
    add x24, x24, #1
    add w26, w26, #1
    add x0, x0, #1
    b 1b
2:  ret

// pdt_dumpq(x0 = tag, w1 = query base or 0xFF): print "TAG: b0 b1 .. b7".
pdt_dumpq:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x27, x28, [sp, #-16]!
    mov x27, x0
    mov w28, w1
    sub sp, sp, #16                     // qbuf @sp+0 (8), wr @sp+8
    cmp w28, #0xFF
    b.eq dq_none
    strb w28, [sp, #8]
    adrp x9, g_touch_addr
    add x9, x9, :lo12:g_touch_addr
    ldr w0, [x9]
    add x1, sp, #8
    mov w2, #1
    add x3, sp, #0
    mov w4, #8
    bl i2c2_write_read
    cbnz x0, dq_err
    mov x0, x27
    bl pdt_str
    mov w28, wzr
dq_loop:
    mov w0, #' '
    bl pdt_chr
    ldrb w0, [sp, x28]
    bl pdt_hex
    add x28, x28, #1
    cmp x28, #8
    b.lo dq_loop
    adr x0, msg_tp_crlf
    bl pdt_str
    bl pdt_emit
    b dq_ret
dq_none:
    mov x0, x27
    bl pdt_str
    adr x0, msg_pdt_none
    bl pdt_str
    b dq_fin
dq_err:
    mov x0, x27
    bl pdt_str
    adr x0, msg_pdt_qerr
    bl pdt_str
dq_fin:
    adr x0, msg_tp_crlf
    bl pdt_str
    bl pdt_emit
dq_ret:
    add sp, sp, #16
    ldp x27, x28, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// touch_pdt_dump() -- walk the RMI4 Page Description Table on DSX
// I2C2/0x20 (page 0, entries from 0xE9 descending, 3 bytes each:
// [func][data_base][query_base], 0x00 func terminates), printing a
// compact entry list + F01/F11/F12 query bytes to UART and the FB
// console ring (#45 hardware discovery; QEMU mock reads 0 -> n=0).
// x19=cursor x20=count w21=F01q w22=F11q w23=F12q (0xFF = absent).
.global touch_pdt_dump
.type touch_pdt_dump, @function
touch_pdt_dump:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, xzr, [sp, #-16]!
    sub sp, sp, #80
    mov w19, #0xE9
    mov w20, wzr
    mov w21, #0xFF
    mov w22, #0xFF
    mov w23, #0xFF
    mov x25, sp
    mov x24, sp
    mov w26, wzr

    mov w9, #0xFF                       // select RMI4 page 0
    strb w9, [sp, #68]
    mov w9, wzr
    strb w9, [sp, #69]
    adrp x9, g_touch_addr
    add x9, x9, :lo12:g_touch_addr
    ldr w0, [x9]
    add x1, sp, #68
    mov w2, #2
    mov x3, #0
    mov w4, #0
    bl i2c2_write_read
    cbnz x0, pdt_err

    adr x0, msg_pdt_hdr
    bl pdt_str
    adr x0, msg_tp_crlf
    bl pdt_str
    bl pdt_emit

pdt_loop:
    cmp w20, #40
    b.hs pdt_done
    cmp w19, #0x15
    b.lo pdt_done
    strb w19, [sp, #68]
    adrp x9, g_touch_addr
    add x9, x9, :lo12:g_touch_addr
    ldr w0, [x9]
    add x1, sp, #68
    mov w2, #1
    add x3, sp, #64
    mov w4, #3
    bl i2c2_write_read
    cbnz x0, pdt_err
    ldrb w10, [sp, #64]                 // func
    cbz w10, pdt_done
    cmp w10, #1
    b.ne 1f
    ldrb w21, [sp, #66]
    b 9f
1:  cmp w10, #0x11
    b.ne 2f
    ldrb w22, [sp, #66]
    b 9f
2:  cmp w10, #0x12
    b.ne 9f
    ldrb w23, [sp, #66]
9:
    add w9, w26, #13
    cmp w9, #50
    b.ls 1f
    bl pdt_emit
1:
    mov w0, #'F'
    bl pdt_chr
    ldrb w0, [sp, #64]
    bl pdt_hex
    mov w0, #' '
    bl pdt_chr
    mov w0, #'d'
    bl pdt_chr
    ldrb w0, [sp, #65]
    bl pdt_hex
    mov w0, #' '
    bl pdt_chr
    mov w0, #'q'
    bl pdt_chr
    ldrb w0, [sp, #66]
    bl pdt_hex
    mov w0, #' '
    bl pdt_chr
    add w20, w20, #1
    sub w19, w19, #3
    b pdt_loop

pdt_done:
    cmp w26, #0
    b.eq 1f
    bl pdt_emit
1:
    adr x0, msg_pdt_end
    bl pdt_str
    mov w0, w20
    bl pdt_hex
    adr x0, msg_tp_crlf
    bl pdt_str
    bl pdt_emit
    b pdt_queries
pdt_err:
    cmp w26, #0
    b.eq 1f
    bl pdt_emit
1:
    adr x0, msg_pdt_err
    bl pdt_str
    adr x0, msg_tp_crlf
    bl pdt_str
    bl pdt_emit
pdt_queries:
    adr x0, msg_q01
    mov w1, w21
    bl pdt_dumpq
    adr x0, msg_q11
    mov w1, w22
    bl pdt_dumpq
    adr x0, msg_q12
    mov w1, w23
    bl pdt_dumpq
    add sp, sp, #80
    ldp x27, xzr, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
.balign 4
i2c_bus_bases:
    .word 0x11007000, 0x11008000, 0x11009000, 0x11010000, 0x11011000
#ifndef PLATFORM_MT6795
.balign 8
i2c_mock_lo:
    .quad 0x0100010401000000
    .quad 0x0000000000000000
    .quad 0x0000000100000000
    .quad 0x0410010000000000
    .quad 0x0000000000010000
i2c_mock_hi:
    .quad 0x8000300100000100
    .quad 0x0020010000000000
    .quad 0x8000080000000000
    .quad 0x0000000000000000
    .quad 0x0000000000000000
touch_mock_prod:
    .ascii "DSX-MOCK\0\0"
#endif
hex_digits:
    .ascii "0123456789abcdef"
msg_tp_ok:   .asciz "touch: I2C2 0x20 mfr_id=0x"
msg_tp_err:  .asciz "touch: I2C2 0x20 rc=0x"
msg_tpmux_pre: .asciz "TPMUX mode="
msg_tpmux_mid: .asciz " rc=0x"
msg_tscan_pre: .asciz "TSCAN i="
msg_tscan_mid: .asciz " a=0x"
msg_tscan_mid2: .asciz " rc=0x"
msg_tretry: .asciz "TRETRY n="
ts_addrs: .word 0x20, 0x38, 0x22
ts_timings: .word 0x012A, 0x001C     // 100kHz (s=2,step=43), 300kHz (s=1,step=29) - I2C source is 17062kHz
tve_cands: .quad 0x053E, 0x03D4
tve_cands2: .quad 0x056A, 0x03E0
msg_hwcid_pre: .asciz "HWCID=0x"
msg_fsm_pre: .asciz " FSM=0x"
msg_enstat_pre: .asciz " ENSTAT1=0x"
msg_vgp1_try: .asciz "VGP1 try a=0x"
msg_tvscan_pre: .asciz "TVSCAN c=0x"
msg_rst_pre: .asciz "RST56 dir/dout/din=0x"
msg_rst_mid: .asciz "/0x"
msg_rst_mid2: .asciz "/0x"
msg_rst_done: .asciz "RST56 pulsed modewas=0x"
msg_tvscan_mid: .asciz " v="
msg_vgp1_val: .asciz " val=0x"
msg_i2c_stat_pre: .asciz " stat=0x"
msg_i2c_fifo_pre: .asciz " fifo=0x"
msg_tp_prod: .asciz "touch: prod="
msg_tp_crlf: .asciz "\r\n"
msg_i2c_scan_hdr: .asciz "i2c scan bus="
msg_i2c_scan_dev: .asciz "i2c"
msg_i2c_scan_addr: .asciz " addr=0x"
msg_crlf_i2c:     .asciz "\r\n"
msg_pdt_hdr: .asciz "DSX PDT:"
msg_pdt_end: .asciz "PDTend n="
msg_pdt_err: .asciz "PDT I2CERR"
msg_pdt_none: .asciz " --"
msg_pdt_qerr: .asciz " ERR"
msg_q01: .asciz "F01Q:"
msg_q11: .asciz "F11Q:"
msg_q12: .asciz "F12Q:"
