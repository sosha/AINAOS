// drivers/mmc_mtk.S — eMMC (MSDC0) driver for MT6795.
// 
// Register map (MSDC0 base = 0x11230000, 64 KiB; per stock DTB reg=<0x11230000 0x10000>):
// Source: Linux kernel drivers/mmc/host/mtk-mmc/sd.h, mtk_mmc.h (MT6795 compatible)
// and MT6795 datasheet section "MSDC". The layout is common across MT65xx/MT67xx.
//
// 0x000   MSDC_CFG          Config register
// 0x004   MSDC_IOCON        IO configuration
// 0x008   MSDC_PS           Power save
// 0x00C   MSDC_INT          Interrupt status
// 0x010   MSDC_INTEN        Interrupt enable
// 0x014   MSDC_FIFOCS       FIFO control/status
// 0x018   MSDC_TXDATA       TX data port
// 0x01C   MSDC_RXDATA       RX data port
// 0x020   SDC_CFG           SD config
// 0x024   SDC_CMD           SD command
// 0x028   SDC_ARG           SD argument
// 0x02C   SDC_STS           SD status
// 0x030   SDC_RESP0         Response 0
// 0x034   SDC_RESP1         Response 1
// 0x038   SDC_RESP2         Response 2
// 0x03C   SDC_RESP3         Response 3
// 0x040   SDC_BLK_NUM       Block count
// 0x044   SDC_CSTS          Card status
// 0x048   SDC_CSTS_EN       Card status enable
// 0x04C   MSDC_DMA_CFG      DMA config
// 0x050   MSDC_DMA_SA       DMA start address
// 0x054   MSDC_DMA_CA       DMA current address
// 0x058   MSDC_DMA_CTRL     DMA control
// 0x05C   MSDC_DMA_LEN      DMA length
// 0x060   MSDC_PATCH_BIT    Patch bit (MT6572+)
// 0x064   MSDC_DAT_RDDLY    Data read delay
// 0x068   MSDC_DAT_WRDLY    Data write delay
// 0x070   MSDC_PAD_TUNE     Pad tune
// 0x074   MSDC_DAT_RDDLY1   Data read delay 1
// 0x078   MSDC_DAT_RDDLY2   Data read delay 2
// 0x080   MSDC_HW_DBG       HW debug
// 0x084   MSDC_VERSION      Version register
// 0x088   MSDC_ECO_VER      ECO version
// 0x0F0   MSDC_PAD_TUNE0    Pad tune 0 (MT6795+)
// 0x0F4   MSDC_PAD_TUNE1    Pad tune 1
// 0x0FC   MSDC_DAT_RDDLY3   Data read delay 3
// 0x100   MSDC_HS400_DLY    HS400 delay
// 0x104   MSDC_HS400_DLY1   HS400 delay 1
//
// SDC_CMD bits:
//   [13:8]  CMD_IDX      command index
//   [7]     CMD_RESP     response type (0=no response, 1=R1/R1b/R3/R5/R6/R7, 2=R2, 3=R4)
//   [6]     CMD_LONG     long response (R2)
//   [5]     CMD_WDAT     with data
//   [4]     CMD_RW       read(1)/write(0)
//   [3]     CMD_STOP     stop at block gap
//   [2]     CMD_GOIRQ    go IRQ mode
//   [1]     CMD_BLK      block mode (1=block, 0=byte)
//   [0]     CMD_ACT      start command
//
// MSDC_CFG bits:
//   [15]    CKPDN        clock power down
//   [14]    CKSTB        clock stable
//   [13]    START_BIT    start bit check (CRC)
//   [12]    DTOC         data timeout counter
//   [11:8]  SDIO         SDIO mode
//   [7]     RST          software reset
//   [6]     PIO          PIO mode (1=PIO, 0=DMA)
//   [5:3]   BLEN         burst length
//   [2]     RW_STOP      stop at block gap
//   [1]     ATOC         async timeout counter
//   [0]     FIFORDDIS    FIFO read disable
//
// MSDC_IOCON bits (pin pull/reset):
//   [15:12] R_D_SMPL     read data sample edge
//   [11:8]  R_D_DLY      read data delay
//   [7]     RST_DAT      reset DAT line
//   [6]     RST_CMD      reset CMD line
//   [5]     RST_DAT_L    reset DAT low
//   [4]     RST_CMD_L    reset CMD low
//   [3]     PU_DAT       pull-up DAT
//   [2]     PU_CMD       pull-up CMD
//   [1]     PU_DAT1      pull-up DAT[1]
//   [0]     PU_DAT0      pull-up DAT[0]
//
// MSDC_PATCH_BIT (MT6572+):
//   [31]    WR_RD_SWAP   write/read swap
//   [30]    STOP_DLY_SEL stop delay select
//   [29]    CMDF_REG     command register
//   [28]    RD_DAT_SEL   read data select
//   [27]    INT_DAT_LATCH int data latch
//   [26]    WR_DAT_CRC_STS wr data crc status
//   [25]    CMDF_RESP    command response
//   [24]    STOP_CLK_FIX stop clock fix
//   [23]    GET_BUSY_MAIN get busy main
//   [22]    RESP_CRC_CHK resp crc check
//   [21]    CRC_STS_CHK  crc status check
//   [20]    SINGLE_BURST single burst
//   [19]    DATA_SYNC    data sync
//   [18]    BUSY_CHECK   busy check
//   [17]    SAMPLE_RISING sample rising
//   [16]    SAMPLE_FALLING sample falling
//   [15]    CMD_EDGE     command edge
//   [14]    DAT_EDGE     data edge
//   [13]    CKGEN_CK_DLY clock gen clock delay
//   [12]    CKGEN_CK_MODE clock gen clock mode
//   [11]    CMD_EDGE_SEL command edge select
//   [10]    DAT_EDGE_SEL data edge select
//   [9]     MSDC_CKGEN_SEL clock gen select
//   [8]     MSDC_CKGEN_EN clock gen enable
//   [7]     DEBOUNCE_EN  debounce enable
//   [6:4]   DEBOUNCE_CNT debounce count
//   [3]     WRDAT_CRCS_TA_CNTR wr data crcs ta counter
//   [2]     STOP_REQ     stop request
//   [1]     RESP_WAIT_CNT resp wait counter
//   [0]     STOP_WAIT_CNT stop wait counter
//
// SDC_STS bits:
//   [16]    DAT_BUSY     data busy
//   [15]    CMD_BUSY     command busy
//   [14]    DAT_CRC_STS  data CRC status
//   [13]    CMD_CRC_STS  command CRC status
//   [12]    CRC_STS      CRC status
//   [11]    DAT_CRC      data CRC
//   [10]    CMD_CRC      command CRC
//   [9]     DAT_END      data end
//   [8]     CMD_END      command end
//   [7]     DAT_CRCERR   data CRC error
//   [6]     CMD_CRCERR   command CRC error
//   [5]     DAT_TOUT     data timeout
//   [4]     CMD_TOUT     command timeout
//   [3]     RDAT_CRCERR  read data CRC error
//   [2]     WDAT_CRCERR  write data CRC error
//   [1]     RCRC         read CRC
//   [0]     WCRC         write CRC
//
// MSDC_INT bits (same as SDC_STS + FIFO):
//   [17]    SDIO         SDIO interrupt
//   [16]    CDSC         card detect status change
//   [15:0]  see SDC_STS
//
// CMD index constants:
.equ CMD0,   0      // GO_IDLE_STATE
.equ CMD1,   1      // SEND_OP_COND (MMC)
.equ CMD2,   2      // ALL_SEND_CID
.equ CMD3,   3      // SET_RELATIVE_ADDR
.equ CMD7,   7      // SELECT/DESELECT_CARD
.equ CMD8,   8      // SEND_IF_COND
.equ CMD9,   9      // SEND_CSD
.equ CMD13,  13     // SEND_STATUS
.equ CMD16,  16     // SET_BLOCKLEN
.equ CMD17,  17     // READ_SINGLE_BLOCK
.equ CMD18,  18     // READ_MULTIPLE_BLOCK
.equ ACMD41, 41     // SD_SEND_OP_COND
//
// Response types:
.equ RSP_NONE, 0
.equ RSP_R1,   1
.equ RSP_R1B,  1
.equ RSP_R2,   2
.equ RSP_R3,   1
.equ RSP_R4,   3
.equ RSP_R5,   1
.equ RSP_R6,   1
.equ RSP_R7,   1
//
// Block size: 512 bytes (standard eMMC)
.equ MMC_BLOCK_SIZE, 512
//
// Timeout constants (in ms, converted to loops by udelay):
.equ CMD_TIMEOUT_MS,   100
.equ DATA_TIMEOUT_MS,  500
.equ INIT_TIMEOUT_MS,  1000

// Error codes (Linux errno values, negated) — issue #103.
// Classification decides whether mmc_read_block/mmc_write_block retry:
//   transient (retry, max MMC_MAX_ATTEMPTS, exponential backoff):
//     -EILSEQ     command/data CRC error (SDC_STS CMD_CRCERR/DAT_CRCERR/
//                 RDAT_CRCERR/WDAT_CRCERR)
//     -ETIMEDOUT  command/data timeout (SDC_STS *_TOUT or poll expiry,
//                 CMD/DAT busy never cleared)
//   permanent (return immediately, no retry):
//     -ENODEV     driver not initialised
//     -EINVAL     count == 0
//     -EIO        card reported an error in the R1 response (any of bits
//                 31..19 except COM_CRC_ERROR bit 23, which is transient)
// After retries are exhausted the last transient code is returned as-is,
// never masked into a generic code.
.equ EIO,        -5
.equ EILSEQ,     -84
.equ ETIMEDOUT,  -110
.equ ENODEV,     -19
.equ EINVAL,     -22

// Retry policy (#103): up to 3 attempts total per transfer; between
// attempts mmc_transfer_recover() runs, then udelay(1 ms << (attempt-1)),
// i.e. 1 ms after attempt 1 and 2 ms after attempt 2.
.equ MMC_MAX_ATTEMPTS, 3

// SDC_STS bits (same numbering as MSDC_INT, W1C latched events):
.equ STS_WCRC,       (1 << 0)
.equ STS_RCRC,       (1 << 1)
.equ STS_WDAT_CRCERR,(1 << 2)
.equ STS_RDAT_CRCERR,(1 << 3)
.equ STS_CMD_TOUT,   (1 << 4)
.equ STS_DAT_TOUT,   (1 << 5)
.equ STS_CMD_CRCERR, (1 << 6)
.equ STS_DAT_CRCERR, (1 << 7)
.equ STS_CMD_END,    (1 << 8)
.equ STS_DAT_END,    (1 << 9)
.equ STS_CMDBUSY,    (1 << 15)
.equ STS_DATBUSY,    (1 << 16)
// All latched event bits (0..12), written back to MSDC_INT/SDC_STS to clear.
.equ STS_EVENT_MASK, 0x1FFF
// R1 permanent-error mask: bits 31..19 except COM_CRC_ERROR (bit 23).
.equ R1_PERMANENT_MASK, 0xFF780000
//
// MSDC base address:
.equ MSDC0_BASE, 0x11230000
.equ MSDC_REG_SIZE, 0x10000

.section .bss
.align 8
.global g_mmc_initialized
g_mmc_initialized:
    .zero 8

.global g_mmc_rca
g_mmc_rca:
    .zero 4

.global g_mmc_block_size
g_mmc_block_size:
    .zero 4

.global g_mmc_capacity_blocks
g_mmc_capacity_blocks:
    .zero 8

.global g_mmc_csd
g_mmc_csd:
    .zero 16

.global g_mmc_cid
g_mmc_cid:
    .zero 16

// Error-recovery observability (#103): last classified errno from the
// most recent transfer (0 = success) and the cumulative number of
// retries performed. Printed by mmc_print_info().
.global g_mmc_last_error
g_mmc_last_error:
    .zero 8

.global g_mmc_retry_count
g_mmc_retry_count:
    .zero 8

.section .text
.align 4

// ------------------------------------------------------------
// mmc_reg_read(reg_offset) -> x0
// mmc_reg_write(reg_offset, value)
//
// Under MMC_SELFTEST (make mmcselfelf, QEMU only) these talk to a fake
// register block whose SDC_STS/RESP0 behaviour is scripted by
// mmc_fault_selftest below, so the retry/classification logic in this
// file can be exercised without silicon. Real builds are unchanged.
// ------------------------------------------------------------
#ifdef MMC_SELFTEST
    .section .bss
    .align 8
    .global g_mmc_fake_regs
g_mmc_fake_regs:
    .skip 0x100                    // generic storage, offsets 0x00..0xFC
    .global g_mmc_fake_sts
g_mmc_fake_sts:
    .zero 8
    .global g_mmc_fake_resp0
g_mmc_fake_resp0:
    .zero 8
    .global g_mmc_fake_mode        // 0=ok 1=CRC-then-ok 2=timeout 3=R1-perm 4=cmd-CRC
g_mmc_fake_mode:
    .zero 8
    .global g_mmc_fake_fail_left
g_mmc_fake_fail_left:
    .zero 8
    .global g_mmc_fake_cmd_count   // CMD17/18/24/25 issued by the self-test
g_mmc_fake_cmd_count:
    .zero 8
    .global g_mmc_fake_stop_count  // CMD12 issued
g_mmc_fake_stop_count:
    .zero 8
    .global g_mmc_fake_rx_word
g_mmc_fake_rx_word:
    .zero 8
    .section .text
.align 4

.global mmc_reg_read
.type mmc_reg_read, @function
mmc_reg_read:
    cmp x0, #0x2C                  // SDC_STS
    b.eq fake_rd_sts
    cmp x0, #0x1C                  // MSDC_RXDATA
    b.eq fake_rd_rx
    cmp x0, #0x30                  // SDC_RESP0
    b.eq fake_rd_resp0
    adrp x1, g_mmc_fake_regs
    add x1, x1, :lo12:g_mmc_fake_regs
    lsr x2, x0, #2
    ldr w0, [x1, x2, lsl #2]
    ret
fake_rd_sts:
    adrp x1, g_mmc_fake_sts
    add x1, x1, :lo12:g_mmc_fake_sts
    ldr x0, [x1]
    ret
fake_rd_rx:
    adrp x1, g_mmc_fake_rx_word
    add x1, x1, :lo12:g_mmc_fake_rx_word
    ldr x0, [x1]
    add x0, x0, #1
    str x0, [x1]
    ret
fake_rd_resp0:
    adrp x1, g_mmc_fake_resp0
    add x1, x1, :lo12:g_mmc_fake_resp0
    ldr x0, [x1]
    ret
.size mmc_reg_read, . - mmc_reg_read

.global mmc_reg_write
.type mmc_reg_write, @function
mmc_reg_write:
    cmp x0, #0x24                  // SDC_CMD
    b.eq fake_wr_cmd
    cmp x0, #0x2C                  // SDC_STS (W1C)
    b.eq fake_wr_clear
    cmp x0, #0x0C                  // MSDC_INT (W1C)
    b.eq fake_wr_clear
    cmp x0, #0x18                  // MSDC_TXDATA: discard
    b.eq fake_wr_ret
    cmp x0, #0x1C                  // MSDC_RXDATA: discard
    b.eq fake_wr_ret
    adrp x2, g_mmc_fake_regs
    add x2, x2, :lo12:g_mmc_fake_regs
    lsr x3, x0, #2
    str w1, [x2, x3, lsl #2]
fake_wr_ret:
    ret
fake_wr_clear:                     // g_fake_sts &= ~w1 (latched W1C events)
    adrp x2, g_mmc_fake_sts
    add x2, x2, :lo12:g_mmc_fake_sts
    ldr x3, [x2]
    bic x3, x3, x1
    str x3, [x2]
    ret
fake_wr_cmd:
    // x0=0x24, w1=SDC_CMD. Decode idx=[13:8], ACT=bit0.
    tbnz w1, #0, 1f
    ret
1:
    lsr x2, x1, #8
    and x2, x2, #63                // cmd index
    cmp x2, #12
    b.eq fake_wr_stop
    cmp x2, #17
    b.eq fake_wr_data_cmd
    cmp x2, #18
    b.eq fake_wr_data_cmd
    cmp x2, #24
    b.eq fake_wr_data_cmd
    cmp x2, #25
    b.eq fake_wr_data_cmd
    // Any other command: completes cleanly.
    mov w3, #STS_CMD_END
    b fake_wr_set_sts
fake_wr_stop:
    adrp x2, g_mmc_fake_stop_count
    add x2, x2, :lo12:g_mmc_fake_stop_count
    ldr x3, [x2]
    add x3, x3, #1
    str x3, [x2]
    mov w3, #STS_CMD_END
    b fake_wr_set_sts
fake_wr_data_cmd:
    // x2 still holds the cmd index (17/18 read, 24/25 write).
    adrp x4, g_mmc_fake_cmd_count
    add x4, x4, :lo12:g_mmc_fake_cmd_count
    ldr x3, [x4]
    add x3, x3, #1
    str x3, [x4]
    adrp x4, g_mmc_fake_mode
    add x4, x4, :lo12:g_mmc_fake_mode
    ldr x3, [x4]                   // mode
    cmp x3, #2                     // timeout: never complete
    b.eq fake_wr_ret
    cmp x3, #3                     // R1 permanent error
    b.eq fake_wr_r1perm
    cmp x3, #4                     // command CRC error
    b.eq fake_wr_cmdcrc
    cmp x3, #1                     // CRC-then-ok
    b.ne fake_wr_ok
    adrp x4, g_mmc_fake_fail_left
    add x4, x4, :lo12:g_mmc_fake_fail_left
    ldr x3, [x4]
    cbz x3, fake_wr_ok
    sub x3, x3, #1
    str x3, [x4]
    // Data CRC error: DAT_END + read/write CRCERR bit (by idx<24).
    cmp x2, #24
    b.hs 2f
    mov w3, #(STS_CMD_END | STS_DAT_END | STS_RDAT_CRCERR)
    b fake_wr_set_sts
2:
    mov w3, #(STS_CMD_END | STS_DAT_END | STS_WDAT_CRCERR)
    b fake_wr_set_sts
fake_wr_cmdcrc:
    mov w3, #(STS_CMD_END | STS_CMD_CRCERR)
    b fake_wr_set_sts
fake_wr_r1perm:
    adrp x2, g_mmc_fake_resp0
    add x2, x2, :lo12:g_mmc_fake_resp0
    movz w3, #0x4000, lsl #16
    movk w3, #0x8900, lsl #0       // = OUT_OF_RANGE|ILLEGAL_COMMAND|READY_FOR_DATA|tran4
    str x3, [x2]                   // w3 writes zero-extend into x3
    mov w3, #STS_CMD_END
    b fake_wr_set_sts
fake_wr_ok:
    adrp x2, g_mmc_fake_resp0
    add x2, x2, :lo12:g_mmc_fake_resp0
    mov x3, #0x900                 // READY_FOR_DATA | tran state 4, no errors
    str x3, [x2]
    mov w3, #(STS_CMD_END | STS_DAT_END)
fake_wr_set_sts:
    adrp x2, g_mmc_fake_sts
    add x2, x2, :lo12:g_mmc_fake_sts
    uxtw x3, w3
    str x3, [x2]
    ret
.size mmc_reg_write, . - mmc_reg_write

#else // !MMC_SELFTEST
.global mmc_reg_read
.type mmc_reg_read, @function
mmc_reg_read:
    movz x1, #(MSDC0_BASE >> 16), lsl #16
    add x1, x1, x0
    ldr w0, [x1]
    ret
.size mmc_reg_read, . - mmc_reg_read

.global mmc_reg_write
.type mmc_reg_write, @function
mmc_reg_write:
    movz x2, #(MSDC0_BASE >> 16), lsl #16
    add x2, x2, x0
    str w1, [x2]
    ret
.size mmc_reg_write, . - mmc_reg_write
#endif // MMC_SELFTEST

// ------------------------------------------------------------
// mmc_wait_cmd_done(timeout_ms) -> x0 (0=ok, -EILSEQ CRC, -ETIMEDOUT)
// #103: returns are classified so callers can tell transient CRC errors
// from timeouts; the poll-expiry path is a timeout, not a generic error.
// ------------------------------------------------------------
.global mmc_wait_cmd_done
.type mmc_wait_cmd_done, @function
mmc_wait_cmd_done:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // timeout_ms
    movz x20, #CMD_TIMEOUT_MS
    cmp x19, x20
    csel x19, x19, x20, gt           // use provided timeout or default

    // Poll SDC_STS for CMD_END or error
1:
    mov x0, #0x2C                    // SDC_STS
    bl mmc_reg_read
    tbnz w0, #6, wcd_crc             // CMD_CRCERR
    tbnz w0, #4, wcd_tout            // CMD_TOUT
    tbnz w0, #8, 2f                  // CMD_END
    mov x0, #1000                    // 1 ms
    bl udelay
    subs x19, x19, #1
    b.ne 1b
    mov x0, #ETIMEDOUT               // poll expired: the card never answered
    b 4f

2:  // CMD_END latched: re-check the error bits once before success
    mov x0, #0x2C                    // SDC_STS
    bl mmc_reg_read
    tbnz w0, #6, wcd_crc             // CMD_CRCERR
    tbnz w0, #4, wcd_tout            // CMD_TOUT
    mov x0, #0
    b 4f

wcd_crc:
    mov x0, #EILSEQ
    b 4f

wcd_tout:
    mov x0, #ETIMEDOUT

4:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_wait_cmd_done, . - mmc_wait_cmd_done

// ------------------------------------------------------------
// mmc_wait_cmd_idle(timeout_ms) -> x0 (0=idle, -ETIMEDOUT)
// Waits only for CMD_BUSY to clear. Used before issuing a command:
// waiting for a fresh CMD_END here would be wrong both ways — a stale
// CMD_END from the previous command makes it return instantly, and
// after mmc_clear_status() there is no CMD_END left to wait for at all
// (the old pre-wait in mmc_send_cmd had both bugs, #103).
// ------------------------------------------------------------
.global mmc_wait_cmd_idle
.type mmc_wait_cmd_idle, @function
mmc_wait_cmd_idle:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // timeout_ms
    movz x20, #CMD_TIMEOUT_MS
    cmp x19, x20
    csel x19, x19, x20, gt

1:
    mov x0, #0x2C                    // SDC_STS
    bl mmc_reg_read
    tbz w0, #15, 2f                  // CMD_BUSY clear -> idle
    mov x0, #1000                    // 1 ms
    bl udelay
    subs x19, x19, #1
    b.ne 1b
    mov x0, #ETIMEDOUT
    b 3f
2:
    mov x0, #0
3:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_wait_cmd_idle, . - mmc_wait_cmd_idle

// ------------------------------------------------------------
// mmc_send_cmd(cmd_idx, arg, response_type, with_data, rw) -> x0 (0=ok, <0=error)
//   cmd_idx: command index
//   arg: command argument
//   response_type: 0=none, 1=R1/R3/R5/R6/R7, 2=R2, 3=R4
//   with_data: 1=data phase follows, 0=no data
//   rw: 1=read, 0=write
// ------------------------------------------------------------
.global mmc_send_cmd
.type mmc_send_cmd, @function
mmc_send_cmd:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // cmd_idx
    mov x20, x1                      // arg
    mov x21, x2                      // response_type
    mov x22, x3                      // with_data
    mov x23, x4                      // rw

    // Wait for the command engine to go idle before issuing (#103).
    // (Waiting for CMD_END here raced with the previous command's
    // latched CMD_END and broke entirely after status clearing.)
    mov x0, #CMD_TIMEOUT_MS
    bl mmc_wait_cmd_idle
    cbnz x0, cmd_done

    // Write argument
    mov x0, #0x28                    // SDC_ARG
    mov x1, x20
    bl mmc_reg_write

    // Build command register
    // SDC_CMD = (cmd_idx << 8) | (resp_type << 7) | (long_resp << 6) | (with_data << 5) | (rw << 4) | (1 << 0)
    mov w24, w19
    lsl w24, w24, #8                 // cmd_idx << 8
    mov w25, w21
    lsl w25, w25, #7                 // resp_type << 7
    orr w24, w24, w25
    cmp x21, #2                      // R2 is long response
    cset w25, eq
    lsl w25, w25, #6
    orr w24, w24, w25
    cbz x22, 1f
    mov w25, #1
    lsl w25, w25, #5                 // with_data
    orr w24, w24, w25
    cmp x23, #1
    cset w25, eq
    lsl w25, w25, #4                 // rw (read=1)
    orr w24, w24, w25
1:
    mov w25, #1                      // CMD_ACT
    orr w24, w24, w25

    // Write command
    mov x0, #0x24                    // SDC_CMD
    mov x1, x24
    bl mmc_reg_write

    // Wait for command to complete
    mov x0, #CMD_TIMEOUT_MS
    bl mmc_wait_cmd_done

cmd_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_send_cmd, . - mmc_send_cmd

// ------------------------------------------------------------
// mmc_read_response(response_type) -> reads SDC_RESP0..3 into x0..x3
// ------------------------------------------------------------
.global mmc_read_response
.type mmc_read_response, @function
mmc_read_response:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    mov x0, #0x30                    // SDC_RESP0
    bl mmc_reg_read
    mov x1, x0
    mov x0, #0x34                    // SDC_RESP1
    bl mmc_reg_read
    mov x2, x0
    mov x0, #0x38                    // SDC_RESP2
    bl mmc_reg_read
    mov x3, x0
    mov x0, #0x3C                    // SDC_RESP3
    bl mmc_reg_read

    ldp x29, x30, [sp], #16
    ret
.size mmc_read_response, . - mmc_read_response

// ------------------------------------------------------------
// mmc_wait_data_done(timeout_ms) -> x0 (0=ok, -EILSEQ CRC, -ETIMEDOUT)
// #103: CRC bits (DAT_CRCERR/RDAT_CRCERR/WDAT_CRCERR) -> -EILSEQ;
// DAT_TOUT or poll expiry -> -ETIMEDOUT. DAT_TOUT was previously
// lumped into the generic error even after DAT_END.
// ------------------------------------------------------------
.global mmc_wait_data_done
.type mmc_wait_data_done, @function
mmc_wait_data_done:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    movz x20, #DATA_TIMEOUT_MS
    cmp x19, x20
    csel x19, x19, x20, gt

1:
    mov x0, #0x2C                    // SDC_STS
    bl mmc_reg_read
    tbnz w0, #7, wdd_crc             // DAT_CRCERR
    tbnz w0, #3, wdd_crc             // RDAT_CRCERR
    tbnz w0, #2, wdd_crc             // WDAT_CRCERR
    tbnz w0, #5, wdd_tout            // DAT_TOUT
    tbnz w0, #9, 2f                  // DAT_END
    mov x0, #1000
    bl udelay
    subs x19, x19, #1
    b.ne 1b
    mov x0, #ETIMEDOUT
    b 4f

2:  // DAT_END latched: re-check error bits once before success
    mov x0, #0x2C
    bl mmc_reg_read
    tbnz w0, #7, wdd_crc
    tbnz w0, #3, wdd_crc
    tbnz w0, #2, wdd_crc
    tbnz w0, #5, wdd_tout
    mov x0, #0
    b 4f

wdd_crc:
    mov x0, #EILSEQ
    b 4f

wdd_tout:
    mov x0, #ETIMEDOUT

4:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_wait_data_done, . - mmc_wait_data_done

// ------------------------------------------------------------
// mmc_clear_status() — clear latched SDC_STS event bits (#103).
// MSDC_INT is write-1-to-clear (same bit layout as SDC_STS); writing
// the latched-event mask to both registers clears the latches where
// they are writable and is ignored where SDC_STS is read-only. Without
// this, a CRCERR latched by a failed attempt makes every subsequent
// wait fail instantly on the stale bit, so retries could never work.
// Preserves x19-x24 (only calls mmc_reg_write).
// ------------------------------------------------------------
.global mmc_clear_status
.type mmc_clear_status, @function
mmc_clear_status:
    str x30, [sp, #-16]!
    mov x0, #0x0C                    // MSDC_INT
    mov w1, #STS_EVENT_MASK
    bl mmc_reg_write
    mov x0, #0x2C                    // SDC_STS
    mov w1, #STS_EVENT_MASK
    bl mmc_reg_write
    ldr x30, [sp], #16
    ret
.size mmc_clear_status, . - mmc_clear_status

// ------------------------------------------------------------
// mmc_drain_rx() — discard stale words left in the RX FIFO by an
// aborted transfer (#103), bounded at 256 words so a bogus FIFO count
// can never hang recovery. RXCNT is MSDC_FIFOCS[7:0] (same layout as
// Linux mtk-mmc/mtk-sd for this IP family).
// Preserves x19-x24.
// ------------------------------------------------------------
.global mmc_drain_rx
.type mmc_drain_rx, @function
mmc_drain_rx:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, #256                    // hard cap on discarded words
1:
    cbz x19, 4f
    mov x0, #0x14                    // MSDC_FIFOCS
    bl mmc_reg_read
    and x20, x0, #0xFF               // RXCNT
    cbz x20, 4f
2:
    cbz x20, 1b
    cbz x19, 4f
    mov x0, #0x1C                    // MSDC_RXDATA (discard)
    bl mmc_reg_read
    sub x19, x19, #1
    sub x20, x20, #1
    b 2b
4:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_drain_rx, . - mmc_drain_rx

// ------------------------------------------------------------
// mmc_transfer_recover(count) — put controller + card back into a
// known state before a retry (#103):
//   1. CMD12 STOP_TRANSMISSION if a multi-block transfer was streaming
//   2. bounded wait for CMD_BUSY/DAT_BUSY to clear (100 ms)
//   3. clear latched status events (mmc_clear_status)
//   4. drain stale RX FIFO words (mmc_drain_rx)
// Best-effort: every step is bounded and its error ignored; the retry
// itself is the real test of whether the card is usable again.
// Preserves x19-x24. Returns 0.
// ------------------------------------------------------------
.global mmc_transfer_recover
.type mmc_transfer_recover, @function
mmc_transfer_recover:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // transfer block count

    // 1. Stop a streaming multi-block transfer (CMD12, R1b).
    cmp x19, #1
    b.ls recover_wait
    mov x0, #12                      // CMD12 STOP_TRANSMISSION
    mov x1, #0
    mov x2, #RSP_R1B
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    // ignore result: recovery continues regardless

recover_wait:
    // 2. Wait for CMD/DAT busy to clear, bounded at 100 ms.
    mov x20, #100
recover_poll:
    mov x0, #0x2C                    // SDC_STS
    bl mmc_reg_read
    mov w1, #(STS_CMDBUSY | STS_DATBUSY)
    and w1, w0, w1
    cbz w1, recover_done
    mov x0, #1000                    // 1 ms
    bl udelay
    subs x20, x20, #1
    b.ne recover_poll

recover_done:
    // 3+4. Clear latched events, drop stale FIFO words.
    bl mmc_clear_status
    bl mmc_drain_rx

    mov x0, #0
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_transfer_recover, . - mmc_transfer_recover

// ------------------------------------------------------------
// mmc_error_is_transient(rc) -> x0 = 1 if rc is -EILSEQ/-ETIMEDOUT
// (retryable), else 0. Pure helper (no MMIO).
// ------------------------------------------------------------
.global mmc_error_is_transient
.type mmc_error_is_transient, @function
mmc_error_is_transient:
    cmp x0, #EILSEQ
    b.eq 1f
    cmp x0, #ETIMEDOUT
    b.ne 2f
1:
    mov x0, #1
    ret
2:
    mov x0, #0
    ret
.size mmc_error_is_transient, . - mmc_error_is_transient

// ------------------------------------------------------------
// mmc_retry_delay_us(attempt) -> x0 = backoff delay in microseconds
// attempt is the just-failed attempt number (1-based):
//   1 -> 1000 us, 2 -> 2000 us, 3 -> 4000 us (clamped at attempt 3).
// Exponential backoff between retries (#103). Pure helper (no MMIO).
// ------------------------------------------------------------
.global mmc_retry_delay_us
.type mmc_retry_delay_us, @function
mmc_retry_delay_us:
    cmp x0, #3
    b.ls 1f
    mov x0, #3
1:
    sub x0, x0, #1                   // exponent = attempt-1 (0..2)
    mov x1, #1000
    lsl x0, x1, x0
    ret
.size mmc_retry_delay_us, . - mmc_retry_delay_us

// ------------------------------------------------------------
// mmc_pio_read_block(buffer, block_size) -> x0 (bytes read or <0 error)
// ------------------------------------------------------------
.global mmc_pio_read_block
.type mmc_pio_read_block, @function
mmc_pio_read_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0                      // buffer
    mov x20, x1                      // block_size

    // Wait for data to be ready (DAT_END)
    mov x0, #DATA_TIMEOUT_MS
    bl mmc_wait_data_done
    cbnz x0, pio_read_done

    // Read from RXDATA port (FIFO) - 32-bit reads
    mov x21, x20
    lsr x21, x21, #2                 // number of 32-bit words
    mov x22, x19                     // dest pointer
1:
    mov x0, #0x1C                    // MSDC_RXDATA
    bl mmc_reg_read
    str w0, [x22], #4
    subs x21, x21, #1
    b.ne 1b

    mov x0, x20                      // return bytes read

pio_read_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_pio_read_block, . - mmc_pio_read_block

// ------------------------------------------------------------
// mmc_init() -> x0 (0=ok, <0=error)
// ------------------------------------------------------------
.global mmc_init
.type mmc_init, @function
mmc_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    // Check if already initialized
    adrp x19, g_mmc_initialized
    add x19, x19, :lo12:g_mmc_initialized
    ldr x20, [x19]
    cbnz x20, init_done_ok

    // Software reset MSDC
    mov x0, #0x00                    // MSDC_CFG
    mov w1, #(1 << 7)                // RST bit
    bl mmc_reg_write
    mov x0, #10000                   // 10 ms
    bl udelay

    // Configure pins (pull-up CMD/DAT)
    mov x0, #0x04                    // MSDC_IOCON
    mov w1, #0x0F                    // PU_DAT | PU_CMD | PU_DAT1 | PU_DAT0
    bl mmc_reg_write

    // Disable clock power down, enable PIO mode
    mov x0, #0x00                    // MSDC_CFG
    mov w1, #(1 << 6)                // PIO mode
    bl mmc_reg_write

    // Set block size to 512
    mov x0, #0x20                    // SDC_CFG
    mov w1, #MMC_BLOCK_SIZE
    bl mmc_reg_write

    // Store block size
    adrp x19, g_mmc_block_size
    add x19, x19, :lo12:g_mmc_block_size
    mov w20, #MMC_BLOCK_SIZE
    str w20, [x19]

    // CMD0: GO_IDLE_STATE
    mov x0, #CMD0
    mov x1, #0
    mov x2, #RSP_NONE
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    // Wait for card to go idle
    mov x0, #10000
    bl udelay

    // CMD8: SEND_IF_COND (voltage check, 2.7-3.6V)
    mov x0, #CMD8
    mov x1, #0x1AA                   // VHS=2.7-3.6V, check pattern=0xAA
    mov x2, #RSP_R7
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    // CMD8 may fail on older cards, that's ok
    mov x0, #0x30                    // SDC_RESP0
    bl mmc_reg_read
    // Check voltage acceptance (bits 8-11 = VHS, bits 0-7 = check pattern)
    // We just continue

    // ACMD41: SD_SEND_OP_COND (with HCS=1 for SDHC/SDXC)
    // First CMD55 (APP_CMD) with RCA=0
    // Actually for eMMC we use CMD1, not ACMD41. Try CMD1 first.
    // Standard eMMC initialization uses CMD1 (SEND_OP_COND)

    mov w24, #100                    // bounded 100 * 10 ms = 1 s timeout
1:  // CMD1 loop: send OCR until card is ready (bit 31 = 1)
    mov x0, #CMD1
    movz w1, #0x8000
    movk w1, #0xFF, lsl #16
    movk w1, #0x40, lsl #0
    mov x2, #RSP_R3
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    mov x0, #0x30                    // SDC_RESP0 (OCR)
    bl mmc_reg_read
    tbnz w0, #31, 2f                 // busy bit set = card ready
    mov x0, #10000                   // 10 ms
    bl udelay
    subs w24, w24, #1
    b.ne 1b
    b init_fail

2:  // Card ready, OCR in x0 (w0)
    // Read OCR for info
    adrp x19, g_mmc_cid
    add x19, x19, :lo12:g_mmc_cid
    // Not storing OCR yet

    // CMD2: ALL_SEND_CID
    mov x0, #CMD2
    mov x1, #0
    mov x2, #RSP_R2
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    bl mmc_read_response
    // CID is 128 bits across RESP3..RESP0 (RESP3[31:0] = CID[127:96])
    // Store CID
    str x3, [x19]                    // RESP3 -> CID[127:96]
    str x2, [x19, #8]                // RESP2 -> CID[95:64]
    str x1, [x19, #16]               // RESP1 -> CID[63:32]
    str x0, [x19, #24]               // RESP0 -> CID[31:0]

    // CMD3: SET_RELATIVE_ADDR (assign RCA=1)
    mov x0, #CMD3
    mov x1, #0x00010000              // RCA = 1 << 16
    mov x2, #RSP_R1
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    mov x0, #0x30                    // SDC_RESP0
    bl mmc_reg_read
    // RCA is in upper 16 bits of response
    lsr w20, w0, #16
    adrp x19, g_mmc_rca
    add x19, x19, :lo12:g_mmc_rca
    str w20, [x19]

    // CMD9: SEND_CSD
    mov x0, #CMD9
    mov x1, #0x00010000              // RCA = 1
    mov x2, #RSP_R2
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    bl mmc_read_response
    // Store CSD
    adrp x19, g_mmc_csd
    add x19, x19, :lo12:g_mmc_csd
    str x3, [x19]
    str x2, [x19, #8]
    str x1, [x19, #16]
    str x0, [x19, #24]

    // Parse CSD for capacity (CSD v1/v2)
    // CSD structure (MMCA v4.4+):
    // CSD[127:126] = CSD_STRUCTURE (should be 1 for v2)
    // CSD[115:112] = SPEC_VERS
    // CSD[109:96]  = TAAC/NSAC
    // CSD[95:84]   = TRAN_SPEED
    // CSD[83:72]   = CCC
    // CSD[71:64]   = READ_BL_LEN
    // CSD[63:62]   = READ_BL_PARTIAL, WRITE_BLK_MISALIGN
    // CSD[61:60]   = READ_BLK_MISALIGN, DSR_IMP
    // CSD[59:48]   = C_SIZE (v1) or C_SIZE (v2)
    // For CSD v2 (CSD_STRUCTURE=1): C_SIZE at [69:48], capacity = (C_SIZE+1)*512KB
    // Extract C_SIZE from RESP1[11:0] | RESP2[23:0] (bits 69:48)
    // RESP3 = CSD[127:96], RESP2 = CSD[95:64], RESP1 = CSD[63:32], RESP0 = CSD[31:0]
    // C_SIZE[21:0] = RESP2[23:2] (CSD[95:74]) << 16 | RESP1[31:16] (CSD[73:48])
    // Actually let's just compute from the 128-bit value
    mov x21, x2                      // RESP2
    mov x22, x1                      // RESP1
    lsr x21, x21, #2                 // RESP2[23:2] -> C_SIZE[21:6]
    lsl x21, x21, #16
    lsr x22, x22, #16                // RESP1[31:16] -> C_SIZE[5:0]
    orr x21, x21, x22                // C_SIZE
    add x21, x21, #1                 // C_SIZE + 1
    lsl x21, x21, #19                // * 512KB = * 512 * 1024 = << 19
    // Capacity in bytes -> blocks (512 bytes each)
    lsr x21, x21, #9                 // divide by 512
    adrp x19, g_mmc_capacity_blocks
    add x19, x19, :lo12:g_mmc_capacity_blocks
    str x21, [x19]

    // CMD7: SELECT_CARD (RCA=1)
    mov x0, #CMD7
    mov x1, #0x00010000
    mov x2, #RSP_R1B
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    // CMD16: SET_BLOCKLEN (512)
    mov x0, #CMD16
    mov x1, #MMC_BLOCK_SIZE
    mov x2, #RSP_R1
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    // Mark initialized
    mov x20, #1
    str x20, [x19]                   // g_mmc_initialized (overwrites capacity, fix below)

    // Fix: re-store capacity
    adrp x19, g_mmc_capacity_blocks
    add x19, x19, :lo12:g_mmc_capacity_blocks
    str x21, [x19]

    // Mark initialized
    adrp x19, g_mmc_initialized
    add x19, x19, :lo12:g_mmc_initialized
    mov x20, #1
    str x20, [x19]

    mov x0, #0
    b init_done

init_fail:
    // Keep the classified error (-EILSEQ/-ETIMEDOUT from mmc_send_cmd)
    // instead of flattening to -1 (#103). Paths that reach here with
    // x0 >= 0 (e.g. the CMD1 busy-loop expiry) are timeouts.
    cmp x0, #0
    b.lt 1f
    mov x0, #ETIMEDOUT
1:
    adrp x9, g_mmc_last_error
    add x9, x9, :lo12:g_mmc_last_error
    str x0, [x9]
    b init_fail_epilogue

init_done:
init_done_ok:
    // Cover the `already initialised` entry too: x0 must be 0 here,
    // not whatever the caller happened to pass in. (Failure paths
    // branch straight to init_fail_epilogue to keep their code.)
    mov x0, #0
init_fail_epilogue:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_init, . - mmc_init

// ------------------------------------------------------------
// mmc_read_block_once(lba, buffer, count) -> x0 (blocks read or <0)
//   One single attempt (CMD17/CMD18 PIO). Errors are classified:
//   -ENODEV not initialised, -EINVAL count==0, -EIO R1 card error,
//   -EILSEQ/-ETIMEDOUT from the wait helpers. mmc_read_block wraps
//   this with the #103 retry/backoff/recovery policy.
// ------------------------------------------------------------
.global mmc_read_block_once
.type mmc_read_block_once, @function
mmc_read_block_once:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // lba
    mov x20, x1                      // buffer
    mov x21, x2                      // count

    // Ensure initialized
    adrp x22, g_mmc_initialized
    add x22, x22, :lo12:g_mmc_initialized
    ldr x23, [x22]
    cbz x23, read_fail_init

    // Check count
    cbz x21, read_fail_count

    // Choose command: CMD17 for single, CMD18 for multi
    cmp x21, #1
    beq read_single

    // Multi-block read: CMD18
    mov x0, #CMD18
    mov x1, x19                      // LBA
    mov x2, #RSP_R1
    mov x3, #1                       // with_data
    mov x4, #1                       // read
    bl mmc_send_cmd
    cbnz x0, read_done               // classified rc preserved (#103)

    // R1 permanent-error check (#103): any of bits 31..19 except
    // COM_CRC_ERROR (bit 23, transient) means the card rejected the
    // command — retrying cannot help, report -EIO.
    mov x0, #0x30                    // SDC_RESP0 (R1)
    bl mmc_reg_read
    movz w22, #0xFF78, lsl #16       // R1_PERMANENT_MASK
    and w22, w0, w22
    cbz w22, 1f
    mov x24, #EIO
    b read_once_stop_fail
1:
    // Set block count
    mov x0, #0x40                    // SDC_BLK_NUM
    mov x1, x21
    bl mmc_reg_write

    // PIO read multiple blocks
    mov x22, x20                     // dest buffer
    mov x23, x21                     // remaining blocks
    adrp x24, g_mmc_block_size
    add x24, x24, :lo12:g_mmc_block_size
    ldr w24, [x24]                   // block size

read_multi_loop:
    mov x0, x22
    mov x1, x24
    bl mmc_pio_read_block
    cmp x0, #0
    b.gt 1f
    mov x24, x0                      // classified rc (-EILSEQ/-ETIMEDOUT)
    b read_once_stop_fail            // stop the streaming transfer first

1:
    add x22, x22, x24                // advance buffer
    subs x23, x23, #1
    b.ne read_multi_loop

    // Send CMD12 to stop multi-block transfer
    mov x0, #12                      // CMD12
    mov x1, #0
    mov x2, #RSP_R1B
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    // Ignore CMD12 errors

    mov x0, x21                      // return count
    b read_done

read_single:
    // CMD17: READ_SINGLE_BLOCK
    mov x0, #CMD17
    mov x1, x19                      // LBA
    mov x2, #RSP_R1
    mov x3, #1                       // with_data
    mov x4, #1                       // read
    bl mmc_send_cmd
    cbnz x0, read_done               // classified rc preserved (#103)

    // R1 permanent-error check (#103), as in the multi-block path.
    mov x0, #0x30                    // SDC_RESP0 (R1)
    bl mmc_reg_read
    movz w22, #0xFF78, lsl #16       // R1_PERMANENT_MASK
    and w22, w0, w22
    cbnz w22, read_r1_perm_single

    // Set block count = 1
    mov x0, #0x40                    // SDC_BLK_NUM
    mov w1, #1
    bl mmc_reg_write

    // PIO read
    mov x0, x20                      // buffer
    adrp x1, g_mmc_block_size
    add x1, x1, :lo12:g_mmc_block_size
    ldr w1, [x1]
    bl mmc_pio_read_block
    cmp x0, #0
    b.gt 2f
    b read_done                      // classified rc preserved (#103)

2:  // Success
    mov x0, #1                       // 1 block read

read_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

read_r1_perm_single:
    mov x0, #EIO                     // permanent card error (#103)
    b read_done

read_once_stop_fail:
    // A multi-block transfer was streaming: stop it (CMD12, result
    // ignored) before returning the saved classified rc in x24 (#103).
    mov x0, #12                      // CMD12 STOP_TRANSMISSION
    mov x1, #0
    mov x2, #RSP_R1B
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    mov x0, x24
    b read_done

read_fail_init:
    mov x0, #ENODEV                  // permanent: not initialised (#103)
    b read_done
read_fail_count:
    mov x0, #EINVAL                  // permanent: count == 0 (#103)
    b read_done

.size mmc_read_block_once, . - mmc_read_block_once

// ------------------------------------------------------------
// mmc_read_block(lba, buffer, count) -> x0 (blocks read or <0 error)
//   Retry wrapper (#103): transient errors (-EILSEQ/-ETIMEDOUT) are
//   retried up to MMC_MAX_ATTEMPTS attempts total, with
//   mmc_transfer_recover() + exponential backoff between attempts.
//   Permanent errors (-ENODEV/-EINVAL/-EIO) return immediately.
//   The last classified error is kept in g_mmc_last_error (0 on
//   success) and every retry bumps g_mmc_retry_count.
// ------------------------------------------------------------
.global mmc_read_block
.type mmc_read_block, @function
mmc_read_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // lba
    mov x20, x1                      // buffer
    mov x21, x2                      // count
    mov x22, #1                      // attempt (1-based)
    mov x23, #0                      // last rc

read_attempt:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl mmc_read_block_once
    cmp x0, #0
    b.gt read_success
    mov x23, x0                      // save classified rc

    adrp x9, g_mmc_last_error
    add x9, x9, :lo12:g_mmc_last_error
    str x23, [x9]

    mov x0, x23
    bl mmc_error_is_transient
    cbz x0, read_ret_rc              // permanent: no retry
    cmp x22, #MMC_MAX_ATTEMPTS
    b.hs read_ret_rc                 // attempts exhausted

    // Bump the retry counter, recover the transfer state, back off.
    adrp x9, g_mmc_retry_count
    add x9, x9, :lo12:g_mmc_retry_count
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]

    mov x0, x21                      // count (for the CMD12 decision)
    bl mmc_transfer_recover

    mov x0, x22                      // failed attempt number
    bl mmc_retry_delay_us
    bl udelay

    add x22, x22, #1
    b read_attempt

read_success:
    mov x24, x0                      // blocks read
    adrp x9, g_mmc_last_error
    add x9, x9, :lo12:g_mmc_last_error
    str xzr, [x9]                    // last_error = 0 on success
    mov x0, x24
    b read_wrap_done

read_ret_rc:
    mov x0, x23
read_wrap_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_read_block, . - mmc_read_block

// ------------------------------------------------------------
// mmc_write_block_once(lba, buffer, count) -> x0 (blocks or <0)
//   One single attempt (CMD24/CMD25 PIO), classified errors as in
//   mmc_read_block_once. mmc_write_block wraps this with the #103
//   retry/backoff/recovery policy.
// ------------------------------------------------------------
.global mmc_write_block_once
.type mmc_write_block_once, @function
mmc_write_block_once:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // lba
    mov x20, x1                      // buffer
    mov x21, x2                      // count

    // Ensure initialized
    adrp x22, g_mmc_initialized
    add x22, x22, :lo12:g_mmc_initialized
    ldr x23, [x22]
    cbz x23, write_fail_init

    // Check count
    cbz x21, write_fail_count

    // Choose command: CMD24 for single, CMD25 for multi
    cmp x21, #1
    beq write_single

    // Multi-block write: CMD25
    mov x0, #25                      // CMD25
    mov x1, x19                      // LBA
    mov x2, #RSP_R1
    mov x3, #1                       // with_data
    mov x4, #0                       // write
    bl mmc_send_cmd
    cbnz x0, write_done              // classified rc preserved (#103)

    // R1 permanent-error check (#103), as in the read path.
    mov x0, #0x30                    // SDC_RESP0 (R1)
    bl mmc_reg_read
    movz w22, #0xFF78, lsl #16       // R1_PERMANENT_MASK
    and w22, w0, w22
    cbz w22, 1f
    mov x24, #EIO
    b write_once_stop_fail
1:
    // Set block count
    mov x0, #0x40                    // SDC_BLK_NUM
    mov x1, x21
    bl mmc_reg_write

    // PIO write multiple blocks
    mov x22, x20                     // src buffer
    mov x23, x21                     // remaining blocks
    adrp x24, g_mmc_block_size
    add x24, x24, :lo12:g_mmc_block_size
    ldr w24, [x24]                   // block size

write_multi_loop:
    // Wait for FIFO ready (TXDATA)
    mov x0, #0x14                    // MSDC_FIFOCS
    bl mmc_reg_read
    tbnz w0, #1, write_fifo_ready    // TXFIFOCNT > 0 means space available
    // Simple polling - in real hardware check FIFO count
    // For now just proceed

write_fifo_ready:
    mov x0, x22
    mov x1, x24
    bl mmc_pio_write_block
    cmp x0, #0
    b.gt 1f
    mov x24, x0                      // classified rc; x24 block-size is dead now
    b write_once_stop_fail           // stop the streaming transfer first

1:
    add x22, x22, x24                // advance buffer
    subs x23, x23, #1
    b.ne write_multi_loop

    // Send CMD12 to stop multi-block transfer
    mov x0, #12                      // CMD12
    mov x1, #0
    mov x2, #RSP_R1B
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    // Ignore CMD12 errors

    mov x0, x21                      // return count
    b write_done

write_single:
    // CMD24: WRITE_SINGLE_BLOCK
    mov x0, #24                      // CMD24
    mov x1, x19                      // LBA
    mov x2, #RSP_R1
    mov x3, #1                       // with_data
    mov x4, #0                       // write
    bl mmc_send_cmd
    cbnz x0, write_done              // classified rc preserved (#103)

    // R1 permanent-error check (#103), as in the read path.
    mov x0, #0x30                    // SDC_RESP0 (R1)
    bl mmc_reg_read
    movz w22, #0xFF78, lsl #16       // R1_PERMANENT_MASK
    and w22, w0, w22
    cbnz w22, write_r1_perm_single

    // Set block count = 1
    mov x0, #0x40                    // SDC_BLK_NUM
    mov w1, #1
    bl mmc_reg_write

    // PIO write
    mov x0, x20                      // buffer
    adrp x1, g_mmc_block_size
    add x1, x1, :lo12:g_mmc_block_size
    ldr w1, [x1]
    bl mmc_pio_write_block
    cmp x0, #0
    b.gt 2f
    b write_done                     // classified rc preserved (#103)

2:  // Success
    mov x0, #1                       // 1 block written

write_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

write_r1_perm_single:
    mov x0, #EIO                     // permanent card error (#103)
    b write_done

write_once_stop_fail:
    // Stop the streaming multi-block transfer (CMD12, result ignored)
    // before returning the saved classified rc in x24 (#103).
    mov x0, #12                      // CMD12 STOP_TRANSMISSION
    mov x1, #0
    mov x2, #RSP_R1B
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    mov x0, x24
    b write_done

write_fail_init:
    mov x0, #ENODEV                  // permanent: not initialised (#103)
    b write_done
write_fail_count:
    mov x0, #EINVAL                  // permanent: count == 0 (#103)
    b write_done

.size mmc_write_block_once, . - mmc_write_block_once

// ------------------------------------------------------------
// mmc_write_block(lba, buffer, count) -> x0 (blocks written or <0)
//   Retry wrapper (#103): same policy as mmc_read_block — transient
//   errors retried up to MMC_MAX_ATTEMPTS with recovery + exponential
//   backoff; permanent errors return immediately. Updates
//   g_mmc_last_error / g_mmc_retry_count.
// ------------------------------------------------------------
.global mmc_write_block
.type mmc_write_block, @function
mmc_write_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // lba
    mov x20, x1                      // buffer
    mov x21, x2                      // count
    mov x22, #1                      // attempt (1-based)
    mov x23, #0                      // last rc

write_attempt:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl mmc_write_block_once
    cmp x0, #0
    b.gt write_success
    mov x23, x0                      // save classified rc

    adrp x9, g_mmc_last_error
    add x9, x9, :lo12:g_mmc_last_error
    str x23, [x9]

    mov x0, x23
    bl mmc_error_is_transient
    cbz x0, write_ret_rc             // permanent: no retry
    cmp x22, #MMC_MAX_ATTEMPTS
    b.hs write_ret_rc                // attempts exhausted

    adrp x9, g_mmc_retry_count
    add x9, x9, :lo12:g_mmc_retry_count
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]

    mov x0, x21                      // count (for the CMD12 decision)
    bl mmc_transfer_recover

    mov x0, x22                      // failed attempt number
    bl mmc_retry_delay_us
    bl udelay

    add x22, x22, #1
    b write_attempt

write_success:
    mov x24, x0                      // blocks written
    adrp x9, g_mmc_last_error
    add x9, x9, :lo12:g_mmc_last_error
    str xzr, [x9]                    // last_error = 0 on success
    mov x0, x24
    b write_wrap_done

write_ret_rc:
    mov x0, x23
write_wrap_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_write_block, . - mmc_write_block

// ------------------------------------------------------------
// mmc_pio_write_block(buffer, size) -> x0 (bytes written or 0 error)
// ------------------------------------------------------------
.global mmc_pio_write_block
.type mmc_pio_write_block, @function
mmc_pio_write_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0                      // buffer
    mov x20, x1                      // size

    // Wait for data phase ready
    mov x0, #DATA_TIMEOUT_MS
    bl mmc_wait_data_done
    cbnz x0, pio_write_done

    // Write to TXDATA port (FIFO) - 32-bit writes
    mov x21, x20
    lsr x21, x21, #2                 // number of 32-bit words
    mov x22, x19                     // src pointer
1:
    ldr w1, [x22], #4
    mov x0, #0x18                    // MSDC_TXDATA
    bl mmc_reg_write
    subs x21, x21, #1
    b.ne 1b

    mov x0, x20                      // return bytes written

pio_write_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_pio_write_block, . - mmc_pio_write_block

// ------------------------------------------------------------
// mmc_print_info() - prints CID, CSD, capacity via uart_puts/uart_puthex
// ------------------------------------------------------------
.global mmc_print_info
.type mmc_print_info, @function
mmc_print_info:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adr x0, msg_init
    bl uart_puts

    // Print CID (128-bit = 16 bytes)
    adrp x19, g_mmc_cid
    add x19, x19, :lo12:g_mmc_cid
    adr x0, msg_cid
    bl uart_puts
    ldr x0, [x19, #8]
    bl uart_puthex
    ldr x0, [x19]
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts

    // Print CSD (128-bit = 16 bytes)
    adrp x19, g_mmc_csd
    add x19, x19, :lo12:g_mmc_csd
    adr x0, msg_csd
    bl uart_puts
    ldr x0, [x19, #8]
    bl uart_puthex
    ldr x0, [x19]
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts

    // Print capacity
    adrp x19, g_mmc_capacity_blocks
    add x19, x19, :lo12:g_mmc_capacity_blocks
    adr x0, msg_cap
    bl uart_puts
    ldr x0, [x19]
    bl uart_putdec
    adr x0, msg_blocks
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts

    // Print capacity in MB
    adr x0, msg_cap_mb
    bl uart_puts
    ldr x0, [x19]
    lsr x0, x0, #11                  // blocks * 512 / 1024 / 1024 = blocks / 2048
    bl uart_putdec
    adr x0, msg_mb
    bl uart_puts

    // #103 recovery observability: last classified error + retries
    adrp x19, g_mmc_last_error
    add x19, x19, :lo12:g_mmc_last_error
    adr x0, msg_last_err
    bl uart_puts
    ldr x0, [x19]
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    adrp x19, g_mmc_retry_count
    add x19, x19, :lo12:g_mmc_retry_count
    adr x0, msg_retries
    bl uart_puts
    ldr x0, [x19]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_print_info, . - mmc_print_info

#ifdef MMC_SELFTEST
// ------------------------------------------------------------
// mmc_fault_selftest() — QEMU fault-injection test for #103.
// Runs against the fake MMIO layer above. Cases:
//   1 CRC error twice, then success     (read retry, 3 attempts)
//   2 CRC error forever                 (-EILSEQ after 3 attempts)
//   3 card never responds               (-ETIMEDOUT after 3 attempts)
//   4 R1 permanent card error           (-EIO, exactly 1 attempt)
//   5 multi-block CRC then success      (CMD12 stop + retry)
//   6 write CRC then success            (write retry)
//   7 command CRC forever               (-EILSEQ after 3 attempts)
//   8 bad args                          (-EINVAL / -ENODEV, no command)
// Prints one line per case and MMC-SELFTEST: PASS/FAIL at the end.
// ------------------------------------------------------------
.type mmc_fake_reset, @function
mmc_fake_reset:                      // x0=mode, x1=fail_left; clobbers x9,x10
    adrp x9, g_mmc_fake_mode
    add x9, x9, :lo12:g_mmc_fake_mode
    str x0, [x9]
    adrp x9, g_mmc_fake_fail_left
    add x9, x9, :lo12:g_mmc_fake_fail_left
    str x1, [x9]
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    str xzr, [x9]
    adrp x9, g_mmc_fake_stop_count
    add x9, x9, :lo12:g_mmc_fake_stop_count
    str xzr, [x9]
    adrp x9, g_mmc_fake_sts
    add x9, x9, :lo12:g_mmc_fake_sts
    str xzr, [x9]
    adrp x9, g_mmc_fake_resp0
    add x9, x9, :lo12:g_mmc_fake_resp0
    str xzr, [x9]
    adrp x9, g_mmc_fake_rx_word
    add x9, x9, :lo12:g_mmc_fake_rx_word
    str xzr, [x9]
    adrp x9, g_mmc_retry_count
    add x9, x9, :lo12:g_mmc_retry_count
    str xzr, [x9]
    adrp x9, g_mmc_last_error
    add x9, x9, :lo12:g_mmc_last_error
    str xzr, [x9]
    ret
.size mmc_fake_reset, . - mmc_fake_reset

.global mmc_fault_selftest
.type mmc_fault_selftest, @function
mmc_fault_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    sub sp, sp, #1024                // read buf [sp,512) + write buf [sp+512,1024)
    mov x20, sp                      // read buffer
    add x21, sp, #512                // write buffer
    mov x19, #0                      // failure count
    mov x9, #0
1:  strb w9, [x21, x9]
    add x9, x9, #1
    cmp x9, #512
    b.ne 1b

    adrp x9, g_mmc_initialized
    add x9, x9, :lo12:g_mmc_initialized
    mov x10, #1
    str x10, [x9]
    // mmc_init would set this; the harness bypasses init (fake MMIO).
    adrp x9, g_mmc_block_size
    add x9, x9, :lo12:g_mmc_block_size
    mov x10, #MMC_BLOCK_SIZE
    str x10, [x9]

    // ---- case 1: CRC twice then ok (read) ----
    mov x0, #1
    mov x1, #2
    bl mmc_fake_reset
    mov x0, #8
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    cmp x0, #1
    b.ne cs1_bad
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    ldr x9, [x9]
    cmp x9, #3
    b.ne cs1_bad
    adrp x9, g_mmc_retry_count
    add x9, x9, :lo12:g_mmc_retry_count
    ldr x9, [x9]
    cmp x9, #2
    b.ne cs1_bad
    adr x0, msg_cs1_ok
    bl uart_puts
    b cs1_done
cs1_bad:
    adr x0, msg_cs1_bad
    bl uart_puts
    add x19, x19, #1
cs1_done:

    // ---- case 2: CRC forever (read) -> -EILSEQ, 3 attempts ----
    mov x0, #1
    mov x1, #99
    bl mmc_fake_reset
    mov x0, #8
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    cmp x0, #EILSEQ
    b.ne cs2_bad
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    ldr x9, [x9]
    cmp x9, #3
    b.ne cs2_bad
    adr x0, msg_cs2_ok
    bl uart_puts
    b cs2_done
cs2_bad:
    adr x0, msg_cs2_bad
    bl uart_puts
    add x19, x19, #1
cs2_done:

    // ---- case 3: no response (read) -> -ETIMEDOUT, 3 attempts ----
    mov x0, #2
    mov x1, #0
    bl mmc_fake_reset
    mov x0, #8
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    cmp x0, #ETIMEDOUT
    b.ne cs3_bad
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    ldr x9, [x9]
    cmp x9, #3
    b.ne cs3_bad
    adr x0, msg_cs3_ok
    bl uart_puts
    b cs3_done
cs3_bad:
    adr x0, msg_cs3_bad
    bl uart_puts
    add x19, x19, #1
cs3_done:

    // ---- case 4: R1 permanent error -> -EIO, exactly 1 attempt ----
    mov x0, #3
    mov x1, #0
    bl mmc_fake_reset
    mov x0, #8
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    cmp x0, #EIO
    b.ne cs4_bad
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    ldr x9, [x9]
    cmp x9, #1
    b.ne cs4_bad
    adrp x9, g_mmc_retry_count
    add x9, x9, :lo12:g_mmc_retry_count
    ldr x9, [x9]
    cbnz x9, cs4_bad
    adr x0, msg_cs4_ok
    bl uart_puts
    b cs4_done
cs4_bad:
    adr x0, msg_cs4_bad
    bl uart_puts
    add x19, x19, #1
cs4_done:

    // ---- case 5: multi-block CRC then ok -> 4 blocks, CMD12 used ----
    mov x0, #1
    mov x1, #1
    bl mmc_fake_reset
    mov x0, #8
    mov x1, x20
    mov x2, #4
    bl mmc_read_block
    cmp x0, #4
    b.ne cs5_bad
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    ldr x9, [x9]
    cmp x9, #2
    b.ne cs5_bad
    adrp x9, g_mmc_fake_stop_count
    add x9, x9, :lo12:g_mmc_fake_stop_count
    ldr x9, [x9]
    cmp x9, #2
    b.hs cs5_okstep
    b cs5_bad
cs5_okstep:
    adr x0, msg_cs5_ok
    bl uart_puts
    b cs5_done
cs5_bad:
    adr x0, msg_cs5_bad
    bl uart_puts
    add x19, x19, #1
cs5_done:

    // ---- case 6: write CRC then ok -> 1 block, 2 attempts ----
    mov x0, #1
    mov x1, #1
    bl mmc_fake_reset
    mov x0, #8
    mov x1, x21
    mov x2, #1
    bl mmc_write_block
    cmp x0, #1
    b.ne cs6_bad
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    ldr x9, [x9]
    cmp x9, #2
    b.ne cs6_bad
    adr x0, msg_cs6_ok
    bl uart_puts
    b cs6_done
cs6_bad:
    adr x0, msg_cs6_bad
    bl uart_puts
    add x19, x19, #1
cs6_done:

    // ---- case 7: command CRC forever -> -EILSEQ, 3 attempts ----
    mov x0, #4
    mov x1, #0
    bl mmc_fake_reset
    mov x0, #8
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    cmp x0, #EILSEQ
    b.ne cs7_bad
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    ldr x9, [x9]
    cmp x9, #3
    b.ne cs7_bad
    adr x0, msg_cs7_ok
    bl uart_puts
    b cs7_done
cs7_bad:
    adr x0, msg_cs7_bad
    bl uart_puts
    add x19, x19, #1
cs7_done:

    // ---- case 8: bad args are permanent and issue no command ----
    mov x0, #0
    mov x1, #0
    bl mmc_fake_reset
    mov x0, #8
    mov x1, x20
    mov x2, #0                     // count==0
    bl mmc_read_block
    cmp x0, #EINVAL
    b.ne cs8_bad
    adrp x9, g_mmc_initialized
    add x9, x9, :lo12:g_mmc_initialized
    str xzr, [x9]                  // not initialised
    mov x0, #8
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    cmp x0, #ENODEV
    b.ne cs8_bad_restore
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    ldr x9, [x9]
    cbnz x9, cs8_bad_restore
    adr x0, msg_cs8_ok
    bl uart_puts
    b cs8_restore
cs8_bad:                           // EINVAL sub-check failed
    adr x0, msg_cs8_bad
    bl uart_puts
    add x19, x19, #1
    b cs8_restore
cs8_bad_restore:                   // later sub-check failed
    adr x0, msg_cs8_bad
    bl uart_puts
    add x19, x19, #1
cs8_restore:
    adrp x9, g_mmc_initialized
    add x9, x9, :lo12:g_mmc_initialized
    mov x10, #1
    str x10, [x9]

    cmp x19, #0
    b.ne cs_fail
    adr x0, msg_mmcst_pass
    bl uart_puts
    b cs_done
cs_fail:
    adr x0, msg_mmcst_fail
    bl uart_puts
cs_done:
    add sp, sp, #1024
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_fault_selftest, . - mmc_fault_selftest

msg_cs1_ok:  .asciz "MMC-SELFTEST: case1 crc-retry-then-ok ok\r\n"
msg_cs1_bad: .asciz "MMC-SELFTEST: case1 FAIL\r\n"
msg_cs2_ok:  .asciz "MMC-SELFTEST: case2 crc-exhausted ok\r\n"
msg_cs2_bad: .asciz "MMC-SELFTEST: case2 FAIL\r\n"
msg_cs3_ok:  .asciz "MMC-SELFTEST: case3 timeout-exhausted ok\r\n"
msg_cs3_bad: .asciz "MMC-SELFTEST: case3 FAIL\r\n"
msg_cs4_ok:  .asciz "MMC-SELFTEST: case4 r1-permanent ok\r\n"
msg_cs4_bad: .asciz "MMC-SELFTEST: case4 FAIL\r\n"
msg_cs5_ok:  .asciz "MMC-SELFTEST: case5 multi-crc-retry ok\r\n"
msg_cs5_bad: .asciz "MMC-SELFTEST: case5 FAIL\r\n"
msg_cs6_ok:  .asciz "MMC-SELFTEST: case6 write-crc-retry ok\r\n"
msg_cs6_bad: .asciz "MMC-SELFTEST: case6 FAIL\r\n"
msg_cs7_ok:  .asciz "MMC-SELFTEST: case7 cmd-crc-exhausted ok\r\n"
msg_cs7_bad: .asciz "MMC-SELFTEST: case7 FAIL\r\n"
msg_cs8_ok:  .asciz "MMC-SELFTEST: case8 bad-args-permanent ok\r\n"
msg_cs8_bad: .asciz "MMC-SELFTEST: case8 FAIL\r\n"
msg_mmcst_pass: .asciz "MMC-SELFTEST: PASS\r\n"
msg_mmcst_fail: .asciz "MMC-SELFTEST: FAIL\r\n"
#endif // MMC_SELFTEST

.section .rodata
msg_init:
    .asciz "MMC: initializing MSDC0 at 0x11230000\r\n"
msg_cid:
    .asciz "MMC: CID = "
msg_csd:
    .asciz "MMC: CSD = "
msg_cap:
    .asciz "MMC: capacity = "
msg_blocks:
    .asciz " blocks (512B)\r\n"
msg_cap_mb:
    .asciz "MMC: capacity = "
msg_mb:
    .asciz " MB\r\n"
msg_last_err:
    .asciz "MMC: last_error = "
msg_retries:
    .asciz "MMC: retries = "
msg_crlf:
    .asciz "\r\n"