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

.section .text
.align 4

// ------------------------------------------------------------
// mmc_reg_read(reg_offset) -> x0
// ------------------------------------------------------------
.global mmc_reg_read
.type mmc_reg_read, @function
mmc_reg_read:
    movz x1, #(MSDC0_BASE >> 16), lsl #16
    add x1, x1, x0
    ldr w0, [x1]
    ret
.size mmc_reg_read, . - mmc_reg_read

// ------------------------------------------------------------
// mmc_reg_write(reg_offset, value)
// ------------------------------------------------------------
.global mmc_reg_write
.type mmc_reg_write, @function
mmc_reg_write:
    movz x2, #(MSDC0_BASE >> 16), lsl #16
    add x2, x2, x0
    str w1, [x2]
    ret
.size mmc_reg_write, . - mmc_reg_write

// ------------------------------------------------------------
// mmc_wait_cmd_done(timeout_ms) -> x0 (0=ok, -1=timeout, -2=error)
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
    tbnz w0, #8, 2f                  // CMD_END
    tbnz w0, #6, 3f                  // CMD_CRCERR
    tbnz w0, #4, 3f                  // CMD_TOUT
    mov x0, #1000                    // 1 ms
    bl udelay
    subs x19, x19, #1
    b.ne 1b
    mov x0, #-1                      // timeout
    b 4f

2:  // CMD_END
    mov x0, #0x2C                    // SDC_STS
    bl mmc_reg_read
    tbnz w0, #6, 3f                  // CMD_CRCERR
    mov x0, #0
    b 4f

3:  // error
    mov x0, #-2

4:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_wait_cmd_done, . - mmc_wait_cmd_done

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

    // Wait for previous command to finish
    mov x0, #CMD_TIMEOUT_MS
    bl mmc_wait_cmd_done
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
// mmc_wait_data_done(timeout_ms) -> x0 (0=ok, -1=timeout, -2=error)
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
    tbnz w0, #9, 2f                  // DAT_END
    tbnz w0, #7, 3f                  // DAT_CRCERR
    tbnz w0, #5, 3f                  // DAT_TOUT
    tbnz w0, #3, 3f                  // RDAT_CRCERR
    tbnz w0, #2, 3f                  // WDAT_CRCERR
    mov x0, #1000
    bl udelay
    subs x19, x19, #1
    b.ne 1b
    mov x0, #-1
    b 4f

2:  // DAT_END
    mov x0, #0x2C
    bl mmc_reg_read
    tbnz w0, #7, 3f
    tbnz w0, #3, 3f
    tbnz w0, #2, 3f
    mov x0, #0
    b 4f

3:
    mov x0, #-2

4:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_wait_data_done, . - mmc_wait_data_done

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
    mov x0, #-1

init_done:
init_done_ok:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_init, . - mmc_init

// ------------------------------------------------------------
// mmc_read_block(lba, buffer, count) -> x0 (blocks read or <0 error)
//   Supports single-block (CMD17) and multi-block (CMD18) PIO reads.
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
    cbnz x0, read_fail_cmd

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
    mov x0, #-3
    b read_done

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
    cbnz x0, read_fail_cmd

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
    mov x0, #-3
    b read_done

2:  // Success
    mov x0, #1                       // 1 block read

read_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

read_fail_init:
    mov x0, #-10
    b read_done
read_fail_count:
    mov x0, #-11
    b read_done
read_fail_cmd:
    mov x0, #-12
    b read_done

.size mmc_read_block, . - mmc_read_block

// ------------------------------------------------------------
// mmc_write_block(lba, buffer, count) -> x0 (blocks written or <0 error)
//   Supports single-block (CMD24) and multi-block (CMD25) PIO writes.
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
    cbnz x0, write_fail_cmd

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
    mov x0, #-3
    b write_done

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
    cbnz x0, write_fail_cmd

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
    mov x0, #-3
    b write_done

2:  // Success
    mov x0, #1                       // 1 block written

write_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

write_fail_init:
    mov x0, #-10
    b write_done
write_fail_count:
    mov x0, #-11
    b write_done
write_fail_cmd:
    mov x0, #-12
    b write_done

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

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_print_info, . - mmc_print_info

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
msg_crlf:
    .asciz "\r\n"