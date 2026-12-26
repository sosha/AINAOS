// hal/mmc_hal.S — eMMC (MSDC0) driver for MT6795.
//
// Register map (MSDC0 base = 0x11230000, 64 KiB; per stock DTB
// reg=<0x11230000 0x10000>). Source: MT6795 vendor kernel
// drivers/misc/mediatek/mmc-host/mt6795/mt_sd.h and sd.c (MediaTek
// Helio X10 tree, cross-checked against the Xiaomi Hermes MT6795
// tree — identical offsets). NOTE: this is the NEWER MSDC generation
// (SDC_* at 0x30.., PATCH_BIT0 at 0xB0, MSDC_CFG clock fields,
// command/data events in MSDC_INT). An earlier version of this
// driver used the legacy MT6572-generation map (SDC at 0x20,
// RST=bit7, PIO=bit6, PATCH_BIT at 0x60); on MT6795 silicon every
// command write landed on a reserved offset and the clock divider
// was never programmed, so CMD0 always timed out — that was the
// #108 root cause (the MSDC clock mux itself is in TOPCKGEN/CKSYS,
// see mmc_init).
//
// 0x000   MSDC_CFG          Config (clock div/mode, RST, PIO)
// 0x004   MSDC_IOCON        IO configuration (DDLSEL etc.)
// 0x008   MSDC_PS           Pin status (CMD/DAT levels, card detect)
// 0x00C   MSDC_INT          Interrupt status (W1C event latches)
// 0x010   MSDC_INTEN        Interrupt enable
// 0x014   MSDC_FIFOCS       FIFO control/status (RX/TX counts, CLR)
// 0x018   MSDC_TXDATA       TX data port (write)
// 0x01C   MSDC_RXDATA       RX data port (read)
// 0x030   SDC_CFG           SD config (DTOC, SDIO, bus width)
// 0x034   SDC_CMD           SD command (rawcmd, see below)
// 0x038   SDC_ARG           SD argument
// 0x03C   SDC_STS           SD status (SDCBUSY/CMDBUSY, read-only)
// 0x040   SDC_RESP0         Response 0
// 0x044   SDC_RESP1         Response 1
// 0x048   SDC_RESP2         Response 2
// 0x04C   SDC_RESP3         Response 3
// 0x050   SDC_BLK_NUM       Block count (multi-block transfers)
// 0x058   SDC_CSTS          Card status
// 0x05C   SDC_CSTS_EN       Card status enable
// 0x060   SDC_DCRC_STS      Data CRC status
// 0x080   SDC_ACMD_RESP     Auto-command response
// 0x090   MSDC_DMA_SA       DMA start address
// 0x098   MSDC_DMA_CTRL     DMA control
// 0x09C   MSDC_DMA_CFG      DMA config
// 0x0B0   MSDC_PATCH_BIT0   Patch bit 0
// 0x0B4   MSDC_PATCH_BIT1   Patch bit 1
// 0x0EC   MSDC_PAD_TUNE     Pad tune
// 0x0F0   MSDC_DAT_RDDLY0   Data read delay 0
//
// SDC_CMD (rawcmd, per vendor msdc_command_start):
//   [5:0]   OPCODE       command index
//   [9:7]   RSPTYP       response type (0=none, 1=R1/R5/R6/R7,
//                        2=R2, 3=R3, 4=R4, 7=R1b)
//   [12:11] DTYP         data type (0=none, 1=single block, 2=multi)
//   [13]    RW           1=write data follows, 0=read/none
//   [14]    STOP         stop transmission (CMD12)
//   [15]    GOIRQ        go IRQ state
//   [30]    VOLSW        voltage switch (unused here)
//   [29:28] AUTO         autocmd23/autocmd12 (unused: explicit CMD12)
//   [27:16] BLKSZ        block size (512; cleared for CMD12)
// Writing SDC_CMD starts the command (no separate ACT bit); SDC_ARG
// must be written first. The controller is busy (SDC_STS.SDCBUSY)
// until the command completes.
//
// MSDC_CFG bits:
//   [0]     MODE         1=SD/MMC mode
//   [1]     CKPDN        clock power-down (1=free-running clock)
//   [2]     RST          software reset (self-clearing)
//   [3]     PIO          PIO mode (1=PIO, 0=DMA)
//   [4]     CKDRVEN      clock drive enable
//   [5]     BV18SDT      1.8 V selected
//   [6]     BV18PSS      1.8 V present (read-only)
//   [7]     CKSTB        clock stable (read-only)
//   [15:8]  CKDIV        clock divider (mode 0: sclk=(src/4)/CKDIV)
//   [17:16] CKMOD        clock mode (W1C: 0=divisor, 1=direct,
//                        2=DDR+div, 3=HS400)
//   [18]    HS400        HS400 mode bit
//   [20:19] START_BIT    start bit check
//   [21]    SCLK_STOP_DDR stop clock in DDR
//
// MSDC_IOCON bits (only DDLSEL used here):
//   [3]     DDLSEL       data delay line select (=1 after probe reset)
//
// MSDC_PS bits:
//   [0]     CDEN         card detect enable (cleared: eMMC is fixed)
//   [1]     CDSTS        card detect status
//   [23:16] DAT          DAT pin levels (bit16 = DAT0)
//   [24]    CMD          CMD pin level
//
// MSDC_INT bits (W1C event latches; write observed bits back to clear):
//   [3]     ACMDRDY      app command ready
//   [4]     ACMDTMO      app command timeout
//   [5]     ACMDCRCERR   app command CRC error
//   [8]     CMDRDY       command/response ready
//   [9]     CMDTMO       command timeout
//   [10]    RSPCRCERR    response CRC error
//   [12]    XFER_COMPL   data transfer complete
//   [14]    DATTMO       data timeout
//   [15]    DATCRCERR    data CRC error
//
// SDC_STS bits:
//   [0]     SDCBUSY      controller busy (command or data)
//   [1]     CMDBUSY      command busy
//   [31]    SWR_COMPL    software reset complete
//
// SDC_CFG bits:
//   [1]     INSWKUP      insert wakeup
//   [17:16] BUSWIDTH     0=1-bit (used throughout: legacy SDR timing)
//   [19]    SDIO         SDIO mode (vendor probe sets it)
//   [20]    SDIOIDE      SDIO interrupt detect enable (cleared)
//   [31:24] DTOC         data timeout counter (DEFAULT_DTOC=3)
//
// MSDC_FIFOCS bits:
//   [7:0]   RXCNT        RX FIFO count (bytes; FIFO is 128 B/32 words)
//   [23:16] TXCNT        TX FIFO count (bytes)
//   [31]    CLR          FIFO clear (self-clearing)
//
// PATCH regs (vendor probe): PATCH_BIT1 = 0xFFFF00C9 (eMMC),
// PATCH_BIT0 bit30 (DETWR_CRCTMO) set. PAD_TUNE = 0.
//
// CMD index constants:
.equ CMD0,   0      // GO_IDLE_STATE
.equ CMD1,   1      // SEND_OP_COND (MMC)
.equ CMD2,   2      // ALL_SEND_CID
.equ CMD3,   3      // SET_RELATIVE_ADDR
.equ CMD6,   6      // SWITCH (eMMC EXT_CSD)
.equ CMD7,   7      // SELECT/DESELECT_CARD
.equ CMD8,   8      // SEND_IF_COND
.equ CMD9,   9      // SEND_CSD
.equ CMD12,  12     // STOP_TRANSMISSION
.equ CMD13,  13     // SEND_STATUS
.equ CMD16,  16     // SET_BLOCKLEN
.equ CMD17,  17     // READ_SINGLE_BLOCK
.equ CMD18,  18     // READ_MULTIPLE_BLOCK
.equ CMD24,  24     // WRITE_BLOCK
.equ CMD25,  25     // WRITE_MULTIPLE_BLOCK
.equ ACMD41, 41     // SD_SEND_OP_COND
//
// Response types (SDC_CMD RSPTYP field bits [9:7], vendor msdc_rsp[]):
.equ RSP_NONE, 0
.equ RSP_R1,   1
.equ RSP_R1B,  7
.equ RSP_R2,   2
.equ RSP_R3,   3
.equ RSP_R4,   4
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
//     -EILSEQ     command/data CRC error (MSDC_INT RSPCRCERR/DATCRCERR)
//     -ETIMEDOUT  command/data timeout (MSDC_INT CMDTMO/DATTMO, poll
//                 expiry, SDC_STS busy never cleared)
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
.equ ERANGE,     -34              // request past the card capacity (#30)

// Retry policy (#103): up to 3 attempts total per transfer; between
// attempts mmc_transfer_recover() runs, then udelay(1 ms << (attempt-1)),
// i.e. 1 ms after attempt 1 and 2 ms after attempt 2.
.equ MMC_MAX_ATTEMPTS, 3

// MSDC_INT event bits (W1C latched events in MSDC_INT, not SDC_STS):
.equ INT_ACMDRDY,    (1 << 3)
.equ INT_ACMDTMO,    (1 << 4)
.equ INT_ACMDCRCERR, (1 << 5)
.equ INT_CMDRDY,     (1 << 8)
.equ INT_CMDTMO,     (1 << 9)
.equ INT_RSPCRCERR,  (1 << 10)
.equ INT_XFER_COMPL, (1 << 12)
.equ INT_DATTMO,     (1 << 14)
.equ INT_DATCRCERR,  (1 << 15)
// Command-phase mask (vendor wints_cmd).
.equ INT_CMD_MASK,   (INT_CMDRDY | INT_CMDTMO | INT_RSPCRCERR | \
                      INT_ACMDRDY | INT_ACMDTMO | INT_ACMDCRCERR)
// Data-phase mask (vendor PIO wints).
.equ INT_DAT_MASK,   (INT_XFER_COMPL | INT_DATTMO | INT_DATCRCERR)
// All W1C event bits we clear, written back to MSDC_INT to clear.
.equ INT_EVENT_MASK, 0xFFFF
// SDC_STS bits (read-only busy flags):
.equ STS_SDCBUSY,    (1 << 0)
.equ STS_CMDBUSY,    (1 << 1)
.equ STS_BUSY_MASK,  0x3
// MSDC_CFG bits:
.equ CFG_MODE,       (1 << 0)
.equ CFG_CKPDN,      (1 << 1)
.equ CFG_RST,        (1 << 2)
.equ CFG_PIO,        (1 << 3)
.equ CFG_CKSTB,      (1 << 7)
.equ CFG_CKDIV_MASK, 0xFF00
.equ CFG_CKMOD_MASK, (0x3 << 16)
.equ CFG_HS400,      (1 << 18)
.equ CFG_START_BIT,  (0x3 << 19)
.equ CFG_SCLK_STOP_DDR, (1 << 21)
// SDC_CFG bits:
.equ SDC_CFG_DTOC3,  (3 << 24)
.equ SDC_CFG_SDIO,   (1 << 19)
// R1 permanent-error mask: bits 31..19 except COM_CRC_ERROR (bit 23).
.equ R1_PERMANENT_MASK, 0xFF780000
//
// MSDC base address:
.equ MSDC0_BASE, 0x11230000
.equ MSDC_REG_SIZE, 0x10000
.equ MSDC_DMA_SA, 0x90
.equ MSDC_DMA_CTRL, 0x98
.equ MSDC_DMA_CFG, 0x9C
.equ MSDC_DMA_LEN, 0xA8
.equ DMA_CTRL_START, (1 << 0)
.equ DMA_CTRL_STOP, (1 << 1)
.equ DMA_CTRL_MODE_DESC, (1 << 8)
.equ DMA_CTRL_BURST_64B, (6 << 12)
.equ DMA_CFG_DECSEN, (1 << 1)
.equ DMA_INT_GPDCSERR, (1 << 18)
.equ DMA_INT_DMAPRO, (1 << 19)
.equ DMA_INT_MASK, (DMA_INT_GPDCSERR | DMA_INT_DMAPRO | INT_DAT_MASK)
.equ DMA_MAX_BD, 1024
.equ DMA_BD_BYTES, 16
.equ DMA_BD_CHUNK, 65024             // 127 whole 512-byte blocks
.equ DMA_PHYS_BASE, 0x40000000
.equ DMA_PHYS_END, 0x60000000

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

// Transfer-mode observability (#30): what the bus actually came up as,
// so a log can distinguish "1-bit/25 MHz" from a future 4/8-bit setup
// without re-deriving it from the init stages.
.global g_mmc_bus_width
g_mmc_bus_width:
    .zero 8                        // data lines: 1, 4 or 8

.global g_mmc_clock_hz
g_mmc_clock_hz:
    .zero 8                        // programmed bus clock hclk/(4*div),
                                   // recorded by mmc_clock_set_div

.global g_mmc_csd
g_mmc_csd:
    .zero 32                       // 4 qword stores (RESP3..RESP0) + pad

.global g_mmc_cid
g_mmc_cid:
    .zero 32                       // (was 16: stores overflowed into
                                   //  g_mmc_last_error/retry_count)

// Error-recovery observability (#103): last classified errno from the
// most recent transfer (0 = success) and the cumulative number of
// retries performed. Printed by mmc_print_info().
.global g_mmc_last_error
g_mmc_last_error:
    .zero 8

.global g_mmc_retry_count
g_mmc_retry_count:
    .zero 8

// Init-stage diagnostics (device bring-up 2026-12-10): mmc_init stores
// the step it is about to attempt (1=CMD0, 2=CMD1 loop, 3=CMD2, 4=CMD3,
// 5=CMD9, 6=CMD7, 7=clock-25MHz, 8=CMD16, 9=OK) so the boot console can
// show exactly where identification died on real hardware (there is no
// UART on the device; the FB console tile is the only channel).
.global g_mmc_init_stage
g_mmc_init_stage:
    .zero 8
.global g_mmc_diag_hclk            // source clock returned by topckgen
g_mmc_diag_hclk:
    .zero 8
.global g_mmc_diag_aux             // last OCR value seen in the CMD1 loop
g_mmc_diag_aux:
    .zero 8
.global g_mmc_diag_cfg             // MSDC_CFG snapshot at init_fail
g_mmc_diag_cfg:
    .zero 8
.global g_mmc_diag_sts             // SDC_STS snapshot at init_fail
g_mmc_diag_sts:
    .zero 8
.global g_mmc_markers_on           // 1 = mmc_stage_marker draws (S2_MARKERS builds)
g_mmc_markers_on:
    .zero 8

.balign 64
.global g_mmc_dma_gpd
g_mmc_dma_gpd:
    .skip 56                         // active GPD + null terminator (28 B each)
.balign 64
.global g_mmc_dma_bd
g_mmc_dma_bd:
    .skip (DMA_MAX_BD * DMA_BD_BYTES)
.balign 8
.global g_mmc_dma_irq_status
g_mmc_dma_irq_status:
    .zero 8
.global g_mmc_dma_active
g_mmc_dma_active:
    .zero 8
.global g_mmc_dma_disabled
g_mmc_dma_disabled:
    .zero 8                         // set after hardware DMA error; PIO fallback
.global g_mmc_dma_buffer
g_mmc_dma_buffer:
    .zero 8
.global g_mmc_dma_bytes
g_mmc_dma_bytes:
    .zero 8
.global g_mmc_dma_direction
g_mmc_dma_direction:
    .zero 8                         // 1=read (device -> memory), 0=write
.global g_mmc_dma_prepare_count
g_mmc_dma_prepare_count:
    .zero 8

.section .text
.align 4

// ------------------------------------------------------------
// mmc_reg_read(reg_offset) -> x0
// mmc_reg_write(reg_offset, value)
//
// Under MMC_SELFTEST (make mmcselfelf, QEMU only) these talk to a fake
// register block whose MSDC_INT/RESP0/FIFOCS behaviour is scripted by
// mmc_fault_selftest below, so the retry/classification logic in this
// file can be exercised without silicon. Real builds are unchanged.
// Fake semantics mirror the new-generation hardware: MSDC_CFG reads
// back CKSTB set and RST self-cleared, MSDC_PS reads DAT0/CMD idle
// high, MSDC_FIFOCS reports a full RX FIFO and an empty TX FIFO
// (both zero in timeout mode 2), SDC_STS always reads not-busy, and
// a write to SDC_CMD latches the scripted MSDC_INT event bits.
// ------------------------------------------------------------
#ifdef MMC_SELFTEST
    .section .bss
    .align 8
    .global g_mmc_fake_regs
g_mmc_fake_regs:
    .skip 0x100                    // generic storage, offsets 0x00..0xFC
    .global g_mmc_fake_sts
g_mmc_fake_sts:
    .zero 8                        // MSDC_INT event latch (W1C)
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
// RAM-backed fake card for the #30 round-trip case: 2048 blocks of
// 1 MiB total. Data commands capture SDC_ARG/SDC_BLK_NUM into
// lba/size and reset ptr; TXDATA stores words, RXDATA returns them.
.global g_mmc_fake_store
g_mmc_fake_store:
    .skip (1 << 20)
.global g_mmc_fake_lba
g_mmc_fake_lba:
    .zero 8
.global g_mmc_fake_size
g_mmc_fake_size:
    .zero 8
.global g_mmc_fake_ptr
g_mmc_fake_ptr:
    .zero 8
.global g_mmc_fake_data_cmd
g_mmc_fake_data_cmd:
    .zero 8
.balign 64
.global g_mmc_test_wbuf
g_mmc_test_wbuf:
    .skip (1 << 20)
.balign 64
.global g_mmc_test_rbuf
g_mmc_test_rbuf:
    .skip (1 << 20)
    .section .text
.align 4

.global mmc_reg_read
.type mmc_reg_read, @function
mmc_reg_read:
    cmp x0, #0x00                  // MSDC_CFG: CKSTB set, RST self-cleared
    b.eq fake_rd_cfg
    cmp x0, #0x08                  // MSDC_PS: DAT0+CMD idle high, CDSTS set
    b.eq fake_rd_ps
    cmp x0, #0x0C                  // MSDC_INT
    b.eq fake_rd_sts
    cmp x0, #0x14                  // MSDC_FIFOCS (synthesised counts)
    b.eq fake_rd_fifocs
    cmp x0, #0x1C                  // MSDC_RXDATA
    b.eq fake_rd_rx
    cmp x0, #0x3C                  // SDC_STS: never busy
    b.eq fake_rd_zero
    cmp x0, #0x40                  // SDC_RESP0
    b.eq fake_rd_resp0
    adrp x1, g_mmc_fake_regs
    add x1, x1, :lo12:g_mmc_fake_regs
    lsr x2, x0, #2
    ldr w0, [x1, x2, lsl #2]
    ret
fake_rd_cfg:
    adrp x1, g_mmc_fake_regs
    add x1, x1, :lo12:g_mmc_fake_regs
    ldr w0, [x1]
    bic w0, w0, #4                 // RST (bit2) self-clears
    orr w0, w0, #0x80              // CKSTB (bit7) reads set
    ret
fake_rd_ps:
    movz w0, #0x0101, lsl #16
    movk w0, #0x0002, lsl #0       // CMD(24)|DAT0(16) high, CDSTS(1)
    ret
fake_rd_fifocs:
    adrp x1, g_mmc_fake_mode
    add x1, x1, :lo12:g_mmc_fake_mode
    ldr x1, [x1]
    cmp x1, #2                     // timeout mode: FIFOs stay empty
    b.eq fake_rd_zero
    // Active data transfer: report the remaining bytes (capped at the
    // 128 B FIFO) so the PIO loop drains exactly one request.
    adrp x1, g_mmc_fake_size
    add x1, x1, :lo12:g_mmc_fake_size
    ldr x1, [x1]
    cbz x1, fake_rd_fifocs_full
    adrp x2, g_mmc_fake_ptr
    add x2, x2, :lo12:g_mmc_fake_ptr
    ldr x2, [x2]
    sub x1, x1, x2                 // bytes still queued
    mov x3, #128
    cmp x1, x3
    csel x1, x1, x3, ls
    mov w0, w1                     // RXCNT, TXCNT=0
    ret
fake_rd_fifocs_full:
    movz w0, #128                  // idle: RXCNT=128 (full), TXCNT=0
    ret
fake_rd_zero:
    mov x0, #0
    ret
fake_rd_sts:
    adrp x1, g_mmc_fake_sts
    add x1, x1, :lo12:g_mmc_fake_sts
    ldr x0, [x1]
    ret
fake_rd_rx:
    // Active transfer: serve the next word from the fake card so a
    // write/read round-trip can be compared byte for byte (#30).
    adrp x1, g_mmc_fake_size
    add x1, x1, :lo12:g_mmc_fake_size
    ldr x1, [x1]
    cbz x1, fake_rd_rx_inc
    adrp x2, g_mmc_fake_ptr
    add x2, x2, :lo12:g_mmc_fake_ptr
    ldr x3, [x2]
    cmp x3, x1
    b.hs fake_rd_zero              // past the request: nothing left
    adrp x4, g_mmc_fake_lba
    add x4, x4, :lo12:g_mmc_fake_lba
    ldr x4, [x4]
    lsl x4, x4, #9                 // lba * 512
    add x9, x4, x3                   // store offset = lba*512 + ptr
    cmp x9, #(1 << 20)
    b.hs fake_rd_zero                // past the fake card (2048 blocks): reads as 0 (#30 review)
    adrp x5, g_mmc_fake_store
    add x5, x5, :lo12:g_mmc_fake_store
    add x5, x5, x4
    ldr w0, [x5, x3]
    add x3, x3, #4
    str x3, [x2]
    ret
fake_rd_rx_inc:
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
    cmp x0, #0x34                  // SDC_CMD
    b.eq fake_wr_cmd
    cmp x0, #0x3C                  // SDC_STS (read-only): discard
    b.eq fake_wr_ret
    cmp x0, #0x0C                  // MSDC_INT (W1C)
    b.eq fake_wr_clear
    cmp x0, #0x18                  // MSDC_TXDATA: store into fake card
    b.eq fake_wr_tx
    cmp x0, #0x1C                  // MSDC_RXDATA: discard
    b.eq fake_wr_ret
    adrp x2, g_mmc_fake_regs
    add x2, x2, :lo12:g_mmc_fake_regs
    lsr x3, x0, #2
    str w1, [x2, x3, lsl #2]
fake_wr_ret:
    ret
fake_wr_tx:
    // MSDC_TXDATA write: next word of the current fake-card request.
    adrp x2, g_mmc_fake_size
    add x2, x2, :lo12:g_mmc_fake_size
    ldr x2, [x2]
    cbz x2, fake_wr_ret              // no active request
    adrp x3, g_mmc_fake_ptr
    add x3, x3, :lo12:g_mmc_fake_ptr
    ldr x4, [x3]
    cmp x4, x2
    b.hs fake_wr_ret                 // past the end: drop
    adrp x5, g_mmc_fake_lba
    add x5, x5, :lo12:g_mmc_fake_lba
    ldr x5, [x5]
    lsl x5, x5, #9                   // lba * 512
    add x9, x5, x4                   // store offset = lba*512 + ptr
    cmp x9, #(1 << 20)
    b.hs fake_wr_ret                 // past the fake card (2048 blocks): drop (#30 review)
    adrp x6, g_mmc_fake_store
    add x6, x6, :lo12:g_mmc_fake_store
    add x6, x6, x5
    str w1, [x6, x4]
    add x4, x4, #4
    str x4, [x3]
    ret
fake_wr_clear:                     // g_fake_sts &= ~w1 (latched W1C events)
    adrp x2, g_mmc_fake_sts
    add x2, x2, :lo12:g_mmc_fake_sts
    ldr x3, [x2]
    bic x3, x3, x1
    str x3, [x2]
    ret
fake_wr_cmd:
    // x0=0x34, w1=SDC_CMD rawcmd. Decode opcode=[5:0]; writing the
    // register starts the command (no ACT bit in this generation).
    and x2, x1, #63                // cmd index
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
    // Any other command: completes cleanly (CMDRDY). CMD1 reports
    // the OCR busy bit so an mmc_init under the fake would progress.
    adrp x2, g_mmc_fake_resp0
    add x2, x2, :lo12:g_mmc_fake_resp0
    mov x3, #0x900
    str x3, [x2]
    and x4, x1, #63
    cmp x4, #1
    b.ne 1f
    movz w3, #0x8000, lsl #16
    movk w3, #0xFF80, lsl #0       // OCR busy=1, voltage accepted
    str x3, [x2]
1:
    mov w3, INT_CMDRDY
    b fake_wr_set_sts
fake_wr_stop:
    adrp x2, g_mmc_fake_stop_count
    add x2, x2, :lo12:g_mmc_fake_stop_count
    ldr x3, [x2]
    add x3, x3, #1
    str x3, [x2]
    adrp x2, g_mmc_fake_resp0
    add x2, x2, :lo12:g_mmc_fake_resp0
    mov x3, #0x900
    str x3, [x2]
    mov w3, INT_CMDRDY
    b fake_wr_set_sts
fake_wr_data_cmd:
    // x2 still holds the cmd index (17/18 read, 24/25 write).
    // Capture the request window from SDC_ARG (0x38) and SDC_BLK_NUM
    // (0x50) so the fake card can serve a real round-trip (#30).
    adrp x5, g_mmc_fake_regs
    add x5, x5, :lo12:g_mmc_fake_regs
    ldr w6, [x5, #0x38]              // lba
    adrp x7, g_mmc_fake_lba
    add x7, x7, :lo12:g_mmc_fake_lba
    str x6, [x7]
    ldr w6, [x5, #0x50]              // block count
    lsl x6, x6, #9                   // count * 512
    adrp x7, g_mmc_fake_size
    add x7, x7, :lo12:g_mmc_fake_size
    str x6, [x7]
    adrp x7, g_mmc_fake_ptr
    add x7, x7, :lo12:g_mmc_fake_ptr
    str xzr, [x7]
    adrp x7, g_mmc_fake_data_cmd
    add x7, x7, :lo12:g_mmc_fake_data_cmd
    str x2, [x7]
    adrp x4, g_mmc_fake_cmd_count
    add x4, x4, :lo12:g_mmc_fake_cmd_count
    ldr x3, [x4]
    add x3, x3, #1
    str x3, [x4]
    adrp x4, g_mmc_fake_mode
    add x4, x4, :lo12:g_mmc_fake_mode
    ldr x3, [x4]                   // mode
    cmp x3, #2                     // timeout: never complete
    b.ne 1f
    mov w3, #0
    b fake_wr_set_sts
1:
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
    // Data CRC error: the response still completes (CMDRDY) and the
    // data phase latches DATCRCERR, as on silicon.
    adrp x4, g_mmc_fake_resp0
    add x4, x4, :lo12:g_mmc_fake_resp0
    mov x3, #0x900
    str x3, [x4]
    mov w3, #(INT_CMDRDY | INT_DATCRCERR)
    b fake_wr_set_sts
fake_wr_cmdcrc:
    mov w3, INT_RSPCRCERR
    b fake_wr_set_sts
fake_wr_r1perm:
    adrp x2, g_mmc_fake_resp0
    add x2, x2, :lo12:g_mmc_fake_resp0
    movz w3, #0x4000, lsl #16
    movk w3, #0x8900, lsl #0       // = OUT_OF_RANGE|ILLEGAL_COMMAND|READY_FOR_DATA|tran4
    str x3, [x2]                   // w3 writes zero-extend into x3
    mov w3, INT_CMDRDY
    b fake_wr_set_sts
fake_wr_ok:
    adrp x2, g_mmc_fake_resp0
    add x2, x2, :lo12:g_mmc_fake_resp0
    mov x3, #0x900                 // READY_FOR_DATA | tran state 4, no errors
    str x3, [x2]
    adrp x2, g_mmc_dma_active
    add x2, x2, :lo12:g_mmc_dma_active
    ldr x4, [x2]                   // DMA is active only for eligible buffers
    cbnz x4, fake_wr_dma_cmd
    mov w3, #(INT_CMDRDY | INT_XFER_COMPL)
    b fake_wr_set_sts
fake_wr_dma_cmd:
    mov w3, #INT_CMDRDY
fake_wr_set_sts:
    adrp x2, g_mmc_fake_sts
    add x2, x2, :lo12:g_mmc_fake_sts
    uxtw x3, w3
    str x3, [x2]
    ret
.size mmc_reg_write, . - mmc_reg_write

.global mmc_fake_dma_complete
.type mmc_fake_dma_complete, @function
mmc_fake_dma_complete:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    adrp x9, g_mmc_fake_mode
    add x9, x9, :lo12:g_mmc_fake_mode
    ldr x9, [x9]
    cmp x9, #2                       // scripted timeout
    b.eq 8f
    adrp x9, g_mmc_fake_sts
    add x9, x9, :lo12:g_mmc_fake_sts
    ldr w10, [x9]
    tst w10, #0xC000                // data CRC/timeout injected by command
    b.ne 7f

    adrp x9, g_mmc_dma_buffer
    add x9, x9, :lo12:g_mmc_dma_buffer
    ldr x19, [x9]
    adrp x9, g_mmc_dma_bytes
    add x9, x9, :lo12:g_mmc_dma_bytes
    ldr x20, [x9]
    mov x0, x20
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    adrp x9, g_mmc_fake_lba
    add x9, x9, :lo12:g_mmc_fake_lba
    ldr x21, [x9]
    lsl x21, x21, #9
    add x22, x21, x20
    mov x23, #(1 << 20)
    cmp x22, x23
    b.hi 8f
    adrp x22, g_mmc_fake_store
    add x22, x22, :lo12:g_mmc_fake_store
    add x22, x22, x21
    adrp x9, g_mmc_dma_direction
    add x9, x9, :lo12:g_mmc_dma_direction
    ldr x24, [x9]
    cbz x24, 2f
    mov x25, #0
1:  cmp x25, x20
    b.hs 3f
    add x28, x22, x25
    add x9, x19, x25
    ldp x26, x27, [x28]
    stp x26, x27, [x9]
    ldp x26, x27, [x28, #16]
    stp x26, x27, [x9, #16]
    add x25, x25, #32
    b 1b
2:  mov x25, #0
4:  cmp x25, x20
    b.hs 3f
    add x28, x19, x25
    add x9, x22, x25
    ldp x26, x27, [x28]
    stp x26, x27, [x9]
    ldp x26, x27, [x28, #16]
    stp x26, x27, [x9, #16]
    add x25, x25, #32
    b 4b
3:  nop
    adrp x9, g_mmc_fake_sts
    add x9, x9, :lo12:g_mmc_fake_sts
    ldr w10, [x9]
    orr w10, w10, #INT_XFER_COMPL
    str w10, [x9]
7:  bl mmc_irq_handler
8:  ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_fake_dma_complete, . - mmc_fake_dma_complete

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

    // Poll MSDC_INT for CMDRDY / RSPCRCERR / CMDTMO (vendor
    // msdc_command_resp_polling). Event bits are W1C: write the
    // observed command-mask bits back to clear them so a stale
    // latch cannot fail the next command instantly.
1:
    mov x0, #0x0C                    // MSDC_INT
    bl mmc_reg_read
    movz w9, #INT_CMD_MASK
    and w1, w0, w9
    cbz w1, 3f
    mov x20, x0                      // save observed events (x20 is
                                     // callee-saved; x2 would be clobbered
                                     // by mmc_reg_write — #108 test bug)
    mov x0, #0x0C
    movz w9, #INT_CMD_MASK
    and w1, w20, w9                  // clear cmd events only (keep DAT*)
    bl mmc_reg_write                 // W1C: clear observed cmd events
    tbnz w20, #10, wcd_crc           // RSPCRCERR
    tbnz w20, #9, wcd_tout           // CMDTMO
    mov x0, #0                       // CMDRDY (or ACMDRDY) latched
    b 4f
3:
    mov x0, #1000                    // 1 ms
    bl udelay
    subs x19, x19, #1
    b.ne 1b
    mov x0, #ETIMEDOUT               // poll expired: the card never answered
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
// Waits only for SDC_STS SDCBUSY/CMDBUSY to clear (vendor
// sdc_is_busy/sdc_is_cmd_busy before every command). Used before
// issuing a command: waiting for a fresh completion event here
// would be wrong both ways — a stale CMDRDY from the previous
// command makes it return instantly, and after mmc_clear_status()
// there is no latched event left to wait for at all (the old
// pre-wait in mmc_send_cmd had both bugs, #103).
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
    mov x0, #0x3C                    // SDC_STS
    bl mmc_reg_read
    tst w0, #STS_BUSY_MASK
    b.eq 2f                          // SDCBUSY+CMDBUSY clear -> idle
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
//   response_type: SDC_CMD RSPTYP (0=none, 1=R1/R5/R6/R7, 2=R2, 3=R3,
//                  4=R4, 7=R1b — see RSP_* constants)
//   with_data: 1=data phase follows, 0=no data
//   rw: legacy caller convention 1=read, 0=write (mapped onto the
//       hardware RW bit, which is 1=write, inside this function)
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
    // (Waiting for a completion event here raced with the previous
    // command's latched CMDRDY and broke entirely after clearing.)
    mov x0, #CMD_TIMEOUT_MS
    bl mmc_wait_cmd_idle
    cbnz x0, cmd_done

    // Vendor sdc_send_cmd order: SDC_ARG first, then SDC_CMD.
    mov x0, #0x38                    // SDC_ARG
    mov x1, x20
    bl mmc_reg_write

    // Build rawcmd (vendor msdc_command_start):
    //   opcode | rsptyp<<7 | blksz<<16 | dtype<<11 | rw<<13 | stop<<14
    // dtype: 17/24 single => 1, 18/25 multi => 2, else with_data=>1.
    // Callers pass rw=1 for reads and rw=0 for writes (legacy API);
    // the hardware RW bit (13) is write=1, so it is set when a data
    // phase follows and rw==0. CMD12 sets STOP and clears BLKSZ.
    mov w24, w19
    mov w9, w21
    lsl w9, w9, #7                   // rsptyp << 7
    orr w24, w24, w9
    mov w9, #MMC_BLOCK_SIZE
    lsl w9, w9, #16                  // blksz << 16
    orr w24, w24, w9
    cmp w19, #CMD12
    b.eq 5f
    cbz x22, 6f                      // no data phase: dtype=0, rw=0
    cmp w19, #CMD18
    b.eq 7f
    cmp w19, #CMD25
    b.eq 7f
    mov w9, #1
    b 8f
7:
    mov w9, #2
8:
    lsl w9, w9, #11                  // dtype << 11
    orr w24, w24, w9
    cmp x23, #0
    b.ne 6f                          // read: RW bit stays 0
    mov w9, #1
    lsl w9, w9, #13                  // RW << 13 (write)
    orr w24, w24, w9
    b 6f
5:
    mov w9, #1
    lsl w9, w9, #14                  // STOP << 14
    orr w24, w24, w9
    mov w9, #0xFFF
    lsl w9, w9, #16
    bic w24, w24, w9                 // vendor: rawcmd &= ~(0xFFF<<16)
6:
    // Write command (the write itself starts it; no ACT bit).
    mov x0, #0x34                    // SDC_CMD
    mov x1, x24
    bl mmc_reg_write

    // Wait for command/response completion (MSDC_INT polling).
    mov x0, #CMD_TIMEOUT_MS
    bl mmc_wait_cmd_done
    cbnz x0, cmd_done

    // R1b responses (CMD7/CMD12): the card may still be busy on
    // DAT0 after the response; wait (bounded) for DAT0 high via
    // MSDC_PS bit16 before issuing anything else.
    cmp x21, #RSP_R1B
    b.ne cmd_done
    mov x19, #100                    // 100 ms bound (x19 is dead here)
9:
    mov x0, #0x08                    // MSDC_PS
    bl mmc_reg_read
    tbnz w0, #16, 10f                // DAT0 high: card ready
    mov x0, #1000
    bl udelay
    subs x19, x19, #1
    b.ne 9b
    mov x0, #ETIMEDOUT
    b cmd_done
10:
    mov x0, #0

cmd_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_send_cmd, . - mmc_send_cmd

// mmc_flush() -> 0 / -errno. Flush the eMMC write cache using the
// standard EXT_CSD FLUSH_CACHE byte (index 32, value 1, write-byte mode).
// QEMU's RAM-backed filesystem uses the stub implementation instead.
.global mmc_flush
.type mmc_flush, @function
mmc_flush:
#ifdef PLATFORM_MT6795
    adrp x9, g_mmc_initialized
    add x9, x9, :lo12:g_mmc_initialized
    ldr x9, [x9]
    cbz x9, mmc_flush_uninit
    mov x0, #CMD6
    movz w1, #0x0100
    movk w1, #0x0320, lsl #16
    mov x2, #RSP_R1B
    mov x3, #0
    mov x4, #0
    b mmc_send_cmd
mmc_flush_uninit:
    mov x0, #-19                  // -ENODEV
    ret
#else
    mov x0, #0                   // synchronous RAM-backed test device
    ret
#endif
.size mmc_flush, . - mmc_flush

// ------------------------------------------------------------
// mmc_read_response(response_type) -> reads SDC_RESP0..3 into x0..x3
// ------------------------------------------------------------
.global mmc_read_response
.type mmc_read_response, @function
mmc_read_response:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    // Stage into callee-saved regs: mmc_reg_read clobbers x1/x2, so
    // staging in x1-x3 across calls (as the old code did, in either
    // order) silently corrupts the values. Returns x0=RESP0..x3=RESP3
    // as documented (the old forward order also returned them rotated,
    // which corrupted the caller's CSD capacity parse).
    mov x0, #0x40                    // SDC_RESP0
    bl mmc_reg_read
    mov x19, x0
    mov x0, #0x44                    // SDC_RESP1
    bl mmc_reg_read
    mov x20, x0
    mov x0, #0x48                    // SDC_RESP2
    bl mmc_reg_read
    mov x21, x0
    mov x0, #0x4C                    // SDC_RESP3
    bl mmc_reg_read
    mov x22, x0
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22

    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_read_response, . - mmc_read_response

// ------------------------------------------------------------
// mmc_wait_data_done(timeout_ms) -> x0 (0=ok, -EILSEQ CRC, -ETIMEDOUT)
// #103/#108: MSDC_INT DATCRCERR -> -EILSEQ; DATTMO -> -ETIMEDOUT;
// XFER_COMPL -> ok; poll expiry -> -ETIMEDOUT. Observed data-mask
// bits are written back (W1C) before returning so the next transfer
// starts from a clean latch.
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
    mov x0, #0x0C                    // MSDC_INT
    bl mmc_reg_read
    movz w9, #INT_DAT_MASK
    and w1, w0, w9
    cbz w1, 3f
    mov x20, x0                      // save observed events
    mov x0, #0x0C
    movz w9, #INT_DAT_MASK
    and w1, w20, w9
    bl mmc_reg_write                 // W1C: clear observed data events
    tbnz w20, #15, wdd_crc           // DATCRCERR
    tbnz w20, #14, wdd_tout          // DATTMO
    mov x0, #0                       // XFER_COMPL latched
    b 4f
3:
    mov x0, #1000
    bl udelay
    subs x19, x19, #1
    b.ne 1b
    mov x0, #ETIMEDOUT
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

// MSDC0 DMA IRQ (GIC SPI 79 -> INTID 111). The handler publishes the W1C
// status here; the waiting transfer also polls MSDC_INT as a lost-IRQ fallback.
.global mmc_irq_handler
.type mmc_irq_handler, @function
mmc_irq_handler:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #0x0C                    // MSDC_INT
    bl mmc_reg_read
    movz w9, #0xD000
    movk w9, #0xC, lsl #16
    and w10, w0, w9
    cbz w10, 1f
    adrp x9, g_mmc_dma_irq_status
    add x9, x9, :lo12:g_mmc_dma_irq_status
    stlr w10, [x9]
    mov x0, #0x0C
    mov w1, w10
    bl mmc_reg_write                 // W1C only observed MSDC events
1:  ldp x29, x30, [sp], #16
    ret
.size mmc_irq_handler, . - mmc_irq_handler

// mmc_dma_prepare(buffer=x0,bytes=x1,read=x2) -> 1 ready, 0 use PIO.
// Build one GPD and a linked list of 16-byte BDs, each <=65024 bytes. The
// accepted buffer range is the identity-mapped low DRAM window used by EL1;
// arbitrary EL0 VAs and non-contiguous mappings fall back to PIO.
.global mmc_dma_prepare
.type mmc_dma_prepare, @function
mmc_dma_prepare:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    mov x19, x0                      // buffer
    mov x20, x1                      // byte count
    mov x21, x2                      // direction
    cbz x20, mdp_no
    tst x19, #3
    b.ne mdp_no
    // Read buffers must be cache-line isolated: invalidating an unaligned
    // edge could discard unrelated dirty bytes sharing its line.
    tst x19, #63
    b.ne mdp_no
    tst x20, #63
    b.ne mdp_no
    add x9, x19, x20
    cmp x9, x19
    b.lo mdp_no
    movz x10, #0x4000, lsl #16      // 0x40000000
    cmp x19, x10
    b.lo mdp_no
    movz x11, #0x6000, lsl #16      // 0x60000000
    cmp x9, x11
    b.hi mdp_no
    adrp x9, g_mmc_dma_disabled
    add x9, x9, :lo12:g_mmc_dma_disabled
    ldr x9, [x9]
    cbnz x9, mdp_no

    // nbd = ceil(bytes / 65024), bounded by the 1024-entry BD array.
    mov x10, #DMA_BD_CHUNK
    sub x10, x10, #1
    add x9, x20, x10
    add x10, x10, #1
    udiv x22, x9, x10
    cmp x22, #DMA_MAX_BD
    b.hi mdp_no
    adrp x23, g_mmc_dma_gpd
    add x23, x23, :lo12:g_mmc_dma_gpd
    adrp x24, g_mmc_dma_bd
    add x24, x24, :lo12:g_mmc_dma_bd

    // One active GPD (HWO|BDP), followed by the vendor-required null GPD.
    stp xzr, xzr, [x23]
    stp xzr, xzr, [x23, #16]
    str xzr, [x23, #24]
    mov w9, #3
    str w9, [x23]
    add x9, x23, #28
    str w9, [x23, #4]
    str w24, [x23, #8]               // first BD PA

    mov x25, #0                      // bytes consumed
    mov x26, x20                     // bytes remaining
    mov x27, #0                      // descriptor index
mdp_bd_loop:
    cmp x27, x22
    b.hs mdp_bd_done
    mov x9, #DMA_BD_CHUNK
    cmp x26, x9
    csel x28, x26, x9, ls            // this BD byte length
    lsl x10, x27, #4
    add x10, x24, x10                // BD address
    mov w11, #0
    sub x12, x22, #1
    cmp x27, x12
    b.ne 1f
    mov w11, #1                      // EOL on final descriptor
1:  str w11, [x10]
    add x12, x10, #DMA_BD_BYTES
    sub x13, x22, #1
    cmp x27, x13
    csel x12, x12, xzr, lo
    str w12, [x10, #4]               // next BD, zero for EOL
    add x12, x19, x25
    str w12, [x10, #8]               // buffer PA (identity mapped)
    str w28, [x10, #12]              // length in low 16 bits
    add x25, x25, x28
    sub x26, x26, x28
    add x27, x27, #1
    b mdp_bd_loop

mdp_bd_done:
    // Clean descriptors, and clean/invalidate data before device ownership.
    mov x0, x23
    mov x1, #56
    bl mmc_dma_cache_clean
    mov x0, x24
    lsl x1, x22, #4
    bl mmc_dma_cache_clean
    mov x0, x19
    mov x1, x20
    cbz x21, mdp_clean_data
    bl mmc_dma_cache_civac
    b mdp_cache_done
mdp_clean_data:
    bl mmc_dma_cache_clean
mdp_cache_done:
    dsb sy

    adrp x9, g_mmc_dma_buffer
    add x9, x9, :lo12:g_mmc_dma_buffer
    str x19, [x9]
    adrp x9, g_mmc_dma_bytes
    add x9, x9, :lo12:g_mmc_dma_bytes
    str x20, [x9]
    adrp x9, g_mmc_dma_direction
    add x9, x9, :lo12:g_mmc_dma_direction
    str x21, [x9]
    adrp x9, g_mmc_dma_irq_status
    add x9, x9, :lo12:g_mmc_dma_irq_status
    stlr xzr, [x9]
    adrp x9, g_mmc_dma_active
    add x9, x9, :lo12:g_mmc_dma_active
    mov x10, #1
    stlr x10, [x9]
    adrp x9, g_mmc_dma_prepare_count
    add x9, x9, :lo12:g_mmc_dma_prepare_count
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]

    // Select descriptor DMA, disable PIO, and arm data/error interrupts.
    mov x0, #0x00                    // MSDC_CFG
    bl mmc_reg_read
    bic w1, w0, #CFG_PIO
    mov x0, #0x00
    bl mmc_reg_write
    mov x0, #MSDC_DMA_CFG
    mov w1, #0                       // vendor checksum optional; use none
    bl mmc_reg_write
    adrp x9, g_mmc_dma_gpd
    add x9, x9, :lo12:g_mmc_dma_gpd
    mov x0, #MSDC_DMA_SA
    mov w1, w9
    bl mmc_reg_write
    mov x0, #0x0C
    movz w1, #0xD000
    movk w1, #0xC, lsl #16
    bl mmc_reg_write                 // clear stale DMA/data events
    mov x0, #0x10                    // MSDC_INTEN
    movz w1, #0xD000
    movk w1, #0xC, lsl #16
    bl mmc_reg_write
#ifdef PLATFORM_MT6795
    mov x0, #111                     // MSDC0 SPI 79 + GIC SPI base 32
    mov x1, #0xA0
    bl gic_route
#endif
    mov x0, #1
    b mdp_done
mdp_no:
    mov x0, #0
mdp_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_dma_prepare, . - mmc_dma_prepare

// Cache-line helpers (64-byte Cortex-A53 line). x0=buffer, x1=length.
.type mmc_dma_cache_clean, @function
mmc_dma_cache_clean:
    bic x9, x0, #63
    add x10, x0, x1
    add x10, x10, #63
    bic x10, x10, #63
1:  cmp x9, x10
    b.hs 2f
    dc cvac, x9
    add x9, x9, #64
    b 1b
2:  dsb sy
    ret
.size mmc_dma_cache_clean, . - mmc_dma_cache_clean

.type mmc_dma_cache_civac, @function
mmc_dma_cache_civac:
    bic x9, x0, #63
    add x10, x0, x1
    add x10, x10, #63
    bic x10, x10, #63
1:  cmp x9, x10
    b.hs 2f
    dc civac, x9
    add x9, x9, #64
    b 1b
2:  dsb sy
    ret
.size mmc_dma_cache_civac, . - mmc_dma_cache_civac

// Finish a prepared transfer, returns full byte count or negative errno.
.global mmc_dma_finish
.type mmc_dma_finish, @function
mmc_dma_finish:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    adrp x9, g_mmc_dma_active
    add x9, x9, :lo12:g_mmc_dma_active
    ldar x10, [x9]
    cbz x10, mdf_no_active
    mov x0, #MSDC_DMA_CTRL
    movz w1, #(DMA_CTRL_MODE_DESC | DMA_CTRL_BURST_64B | DMA_CTRL_START)
    bl mmc_reg_write
#ifdef MMC_SELFTEST
    bl mmc_fake_dma_complete
#endif
    mov x20, #DATA_TIMEOUT_MS
mdf_wait:
    adrp x9, g_mmc_dma_irq_status
    add x9, x9, :lo12:g_mmc_dma_irq_status
    ldar w21, [x9]
    cbnz w21, mdf_event
    mov x0, #0x0C
    bl mmc_reg_read
    movz w9, #0xD000
    movk w9, #0xC, lsl #16
    and w21, w0, w9
    cbz w21, mdf_poll
    mov x0, #0x0C
    mov w1, w21
    bl mmc_reg_write                 // bounded polling fallback if IRQ was lost
    b mdf_event
mdf_poll:
    mov x0, #1000
    bl udelay
    subs x20, x20, #1
    b.ne mdf_wait
    mov x21, #INT_DATTMO
mdf_event:
    // Stop DMA, mask its sources and restore the safe PIO setting.
    mov x0, #MSDC_DMA_CTRL
    mov w1, #DMA_CTRL_STOP
    bl mmc_reg_write
    mov x0, #0x10
    mov w1, #0
    bl mmc_reg_write
    mov x0, #0x00
    bl mmc_reg_read
    orr w1, w0, #CFG_PIO
    mov x0, #0x00
    bl mmc_reg_write
    mov x0, #0x0C
    movz w1, #0xD000
    movk w1, #0xC, lsl #16
    bl mmc_reg_write
    adrp x9, g_mmc_dma_active
    add x9, x9, :lo12:g_mmc_dma_active
    stlr xzr, [x9]

    // Device writes must be invalidated before CPU reads the result.
    adrp x9, g_mmc_dma_direction
    add x9, x9, :lo12:g_mmc_dma_direction
    ldr x22, [x9]
    cbz x22, mdf_check
    adrp x9, g_mmc_dma_buffer
    add x9, x9, :lo12:g_mmc_dma_buffer
    ldr x0, [x9]
    adrp x9, g_mmc_dma_bytes
    add x9, x9, :lo12:g_mmc_dma_bytes
    ldr x1, [x9]
    bl mmc_dma_cache_invalidate
mdf_check:
    tbnz w21, #15, mdf_crc
    tbnz w21, #14, mdf_timeout
    tbnz w21, #18, mdf_error
    tbnz w21, #19, mdf_error
    tbnz w21, #12, mdf_success
    // A DMA completion without XFER_COMPL is not a successful transfer.
mdf_error:
    adrp x9, g_mmc_dma_disabled
    add x9, x9, :lo12:g_mmc_dma_disabled
    mov x10, #1
    str x10, [x9]
    mov x0, #EIO
    b mdf_done
mdf_crc:
    mov x0, #EILSEQ
    b mdf_disable
mdf_timeout:
    mov x0, #ETIMEDOUT
mdf_disable:
    adrp x9, g_mmc_dma_disabled
    add x9, x9, :lo12:g_mmc_dma_disabled
    mov x10, #1
    str x10, [x9]
    b mdf_done
mdf_success:
    adrp x9, g_mmc_dma_bytes
    add x9, x9, :lo12:g_mmc_dma_bytes
    ldr x0, [x9]
mdf_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
mdf_no_active:
    mov x0, #ETIMEDOUT
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_dma_finish, . - mmc_dma_finish

.type mmc_dma_cache_invalidate, @function
mmc_dma_cache_invalidate:
    bic x9, x0, #63
    add x10, x0, x1
    add x10, x10, #63
    bic x10, x10, #63
1:  cmp x9, x10
    b.hs 2f
    dc ivac, x9
    add x9, x9, #64
    b 1b
2:  dsb sy
    ret
.size mmc_dma_cache_invalidate, . - mmc_dma_cache_invalidate

.global mmc_dma_cancel
.type mmc_dma_cancel, @function
mmc_dma_cancel:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x9, g_mmc_dma_active
    add x9, x9, :lo12:g_mmc_dma_active
    ldar x10, [x9]
    cbz x10, 1f
    mov x0, #MSDC_DMA_CTRL
    mov w1, #DMA_CTRL_STOP
    bl mmc_reg_write
    mov x0, #0x10
    mov w1, #0
    bl mmc_reg_write
    mov x0, #0x00
    bl mmc_reg_read
    orr w1, w0, #CFG_PIO
    mov x0, #0x00
    bl mmc_reg_write
    stlr xzr, [x9]
1:  ldp x29, x30, [sp], #16
    ret
.size mmc_dma_cancel, . - mmc_dma_cancel

// ------------------------------------------------------------
// mmc_clear_status() — clear latched MSDC_INT event bits (#103/#108).
// MSDC_INT is write-1-to-clear; SDC_STS is read-only busy status in
// this generation, so writing it (as the legacy driver did) was a
// no-op against the wrong offset. Writing the full W1C mask clears
// every latched event. Without this, a DATCRCERR latched by a
// failed attempt makes every subsequent wait fail instantly on the
// stale bit, so retries could never work.
// Preserves x19-x24 (only calls mmc_reg_write).
// ------------------------------------------------------------
.global mmc_clear_status
.type mmc_clear_status, @function
mmc_clear_status:
    str x30, [sp, #-16]!
    mov x0, #0x0C                    // MSDC_INT
    mov w1, #INT_EVENT_MASK
    bl mmc_reg_write
    ldr x30, [sp], #16
    ret
.size mmc_clear_status, . - mmc_clear_status

// ------------------------------------------------------------
// mmc_hw_reset() — vendor msdc_reset_hw: set MSDC_CFG.RST and poll
// (bounded) until it self-clears, set MSDC_FIFOCS.CLR and poll
// (bounded) until it self-clears, then write MSDC_INT back to clear
// latched events. Poll failures are ignored: the following command
// timeout classifies the failure. NOTE: the divider/MODE/PIO fields
// programmed before this call survive the soft reset in the vendor
// clock path (msdc_clk_stable ends with msdc_reset_hw), which the
// clock programming below relies on. Preserves x19-x24.
// ------------------------------------------------------------
.global mmc_hw_reset
.type mmc_hw_reset, @function
mmc_hw_reset:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    // 1. MSDC_CFG.RST set + poll clear (bounded 1000 reads).
    mov x0, #0x00                    // MSDC_CFG
    bl mmc_reg_read
    orr w1, w0, #CFG_RST
    mov x0, #0x00
    bl mmc_reg_write
    mov x19, #1000
1:
    mov x0, #0x00
    bl mmc_reg_read
    tbz w0, #2, 2f                   // RST self-cleared
    mov x0, #10
    bl udelay
    subs x19, x19, #1
    b.ne 1b
2:
    // 2. MSDC_FIFOCS.CLR set + poll clear (bounded 1000 reads).
    mov x0, #0x14                    // MSDC_FIFOCS
    mov w1, #(1 << 31)               // CLR (self-clearing)
    bl mmc_reg_write
    mov x19, #1000
3:
    mov x0, #0x14
    bl mmc_reg_read
    tbz w0, #31, 4f                  // CLR self-cleared
    mov x0, #10
    bl udelay
    subs x19, x19, #1
    b.ne 3b
4:
    // 3. Clear latched events by writing MSDC_INT back.
    mov x0, #0x0C                    // MSDC_INT
    bl mmc_reg_read
    mov x1, x0
    mov x0, #0x0C
    bl mmc_reg_write
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_hw_reset, . - mmc_hw_reset

// ------------------------------------------------------------
// mmc_clock_set_div(hclk_hz, target_hz) -> x0 (0=ok, -EINVAL)
// Vendor msdc_set_mclk/msdc_clk_stable mode 0 (divisor): the
// divider field carries div and CKMOD=0 so that
//   sclk = (hclk/4) / div,  div = ceil(hclk / (4*target_hz))
// (minimum div 1). Programs MSDC_CFG.CKDIV/CKMOD/HS400 (masking
// bits [18:8] = 0x7FF00, CKMOD written with 0 = divisor mode),
// polls CKSTB bounded (failure ignored per vendor; CMD0 classifies
// a dead clock anyway), retries once with div+1 (vendor quirk),
// and finishes with mmc_hw_reset(). CKPDN is left untouched (0 =
// auto-gated clock after reset, as in the vendor normal path).
// Preserves x19-x24. hclk/target are passed in x0/x1.
// ------------------------------------------------------------
.global mmc_clock_set_div
.type mmc_clock_set_div, @function
mmc_clock_set_div:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                      // hclk_hz
    mov x20, x1                      // target_hz
    cbz x20, 9f
    cbz x19, 9f
    // div = (hclk + 4*target - 1) / (4*target), clamped to 1..255
    lsl x21, x20, #2                 // 4*target
    add x22, x19, x21
    sub x22, x22, #1
    udiv x22, x22, x21
    cmp x22, #0
    b.ne 5f
    mov x22, #1                      // div==0 -> 1 (ceil is >=1 whenever
5:                                   // hclk >= target; safety clamp only)
    // NOTE: the previous csinc x22, xzr, x22, eq was wrong: on the
    // non-zero path CSINC takes the Rn operand (xzr), zeroing the
    // divider — identification then ran at hclk/4 (~50 MHz) and real
    // eMMC never answered (found on-device via #105/#108, 2026-12-10;
    // QEMU stub/fake-MMIO tests cannot see a clock value).
    mov x21, #255
    cmp x22, x21
    csel x22, x22, x21, ls           // div>255 -> 255
    mov x21, x22                     // div
    // attempt 1: div, attempt 2: div+1 (vendor quirk) — bounded loop
    mov x22, #0                      // attempt counter
1:
    mov x0, #0x00                    // MSDC_CFG
    bl mmc_reg_read
    mov w1, w0
    bic w1, w1, #0x7FF00             // clear CKDIV|CKMOD|HS400
    add w2, w21, w22                 // div + attempt (0, then vendor +1)
    lsl w2, w2, #8                   // << 8 into CKDIV
    and w2, w2, #0xFF00
    orr w1, w1, w2
    mov x0, #0x00
    bl mmc_reg_write
    // poll CKSTB bounded (1000 reads ~= vendor msdc_retry window)
    mov x23, #1000
2:
    mov x0, #0x00
    bl mmc_reg_read
    tbnz w0, #7, 3f                  // CKSTB set: clock stable
    mov x0, #10
    bl udelay
    subs x23, x23, #1
    b.ne 2b
3:
    // second write of the plain divider, as vendor msdc_clk_stable
    mov x0, #0x00
    bl mmc_reg_read
    mov w1, w0
    bic w1, w1, #0xFF00
    orr w1, w1, w21, lsl #8
    mov x0, #0x00
    bl mmc_reg_write
    bl mmc_hw_reset
    cbnz x23, 4f                     // CKSTB seen (poll counter >0): done
    // CKSTB never seen: one retry with div+1, then finish regardless
    // (vendor retries the whole stable sequence; CMD0 classifies).
    cmp x22, #0
    b.ne 8f
    mov x22, #1
    b 1b
4:
    mov x0, #0
    b 10f
8:
    mov x0, #0                       // failure tolerated (see header)
    b 10f
9:
    mov x0, #EINVAL
10:
    cbnz x0, clk_done
    // Record the programmed bus clock hclk/(4*div) for mmc_print_info
    // (#30 review: was a hardcoded 25 MHz in mmc_init).
    mov x9, #4
    mul x9, x21, x9
    udiv x9, x19, x9
    adrp x10, g_mmc_clock_hz
    add x10, x10, :lo12:g_mmc_clock_hz
    str x9, [x10]
clk_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_clock_set_div, . - mmc_clock_set_div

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
// known state before a retry (#103/#108):
//   1. CMD12 STOP_TRANSMISSION if a multi-block transfer was streaming
//   2. bounded wait for SDC_STS SDCBUSY/CMDBUSY to clear (100 ms)
//   3. soft-reset the controller + FIFO, clear latched events
//      (mmc_hw_reset; divider/MODE survive, per vendor msdc_clk_stable)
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
    // 2. Wait for SDCBUSY/CMDBUSY to clear, bounded at 100 ms.
    mov x20, #100
recover_poll:
    mov x0, #0x3C                    // SDC_STS
    bl mmc_reg_read
    tst w0, #STS_BUSY_MASK
    b.eq recover_done
    mov x0, #1000                    // 1 ms
    bl udelay
    subs x20, x20, #1
    b.ne recover_poll

recover_done:
    // 3+4. Soft-reset hw, clear latched events, drop stale FIFO words.
    bl mmc_hw_reset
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
// mmc_pio_read_block(buffer, size) -> x0 (bytes read or <0 error)
// #108: vendor-style PIO receive — drain RXDATA while MSDC_FIFOCS
// RXCNT (bytes) allows, watching MSDC_INT DATCRCERR/DATTMO, then
// wait for XFER_COMPL (mmc_wait_data_done) for the whole transfer.
// `size` is the full transfer size (count*512 from the _once
// wrappers), so XFER_COMPL semantics match the vendor PIO path.
// Bounded by DATA_TIMEOUT_MS of no-progress polling.
// ------------------------------------------------------------
.global mmc_pio_read_block
.type mmc_pio_read_block, @function
mmc_pio_read_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // dest pointer (advances)
    mov x20, x1                      // remaining bytes
    mov x22, x1                      // total size (return value)
    mov x21, #DATA_TIMEOUT_MS        // no-progress budget (ms)
    cbz x20, pio_read_xfer

pio_read_loop:
    // Data-phase errors first (latched in MSDC_INT).
    mov x0, #0x0C                    // MSDC_INT
    bl mmc_reg_read
    tbnz w0, #15, pio_read_crc       // DATCRCERR
    tbnz w0, #14, pio_read_tmo       // DATTMO
    cbz x20, pio_read_xfer           // all bytes drained
    mov x0, #0x14                    // MSDC_FIFOCS
    bl mmc_reg_read
    and x9, x0, #0xFF                // RXCNT (bytes)
    cbz x9, pio_read_poll
    cmp x9, x20
    csel x9, x9, x20, ls             // chunk = min(RXCNT, remaining)
    lsr x9, x9, #2                   // whole words available
    cbz x9, pio_read_poll
    mov x23, x9                      // words this chunk
pio_read_word:
    mov x0, #0x1C                    // MSDC_RXDATA
    bl mmc_reg_read
    str w0, [x19], #4
    sub x20, x20, #4
    subs x23, x23, #1
    b.ne pio_read_word
    b pio_read_loop

pio_read_poll:
#ifdef PLATFORM_MT6795
    mov x0, #1                     // 1 ms cooperative sleep
    bl task_sleep
#else
    mov x0, #1000                  // 1 ms busy spin (QEMU fast path)
    bl udelay
#endif
    subs x21, x21, #1
    b.ne pio_read_loop
    mov x0, #ETIMEDOUT
    b pio_read_done

pio_read_xfer:
    mov x0, #DATA_TIMEOUT_MS
    bl mmc_wait_data_done
    cbnz x0, pio_read_done
    mov x0, x22                      // return bytes read
    b pio_read_done

pio_read_crc:
    mov x0, #0x0C
    movz w1, #INT_DAT_MASK
    bl mmc_reg_write                 // W1C: clear data events
    mov x0, #EILSEQ
    b pio_read_done

pio_read_tmo:
    mov x0, #0x0C
    movz w1, #INT_DAT_MASK
    bl mmc_reg_write
    mov x0, #ETIMEDOUT

pio_read_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_pio_read_block, . - mmc_pio_read_block

// ------------------------------------------------------------
// mmc_topckgen_hclk() -> x0 = MSDC0 source clock (hclk) in Hz
// #108: reads TOPCKGEN CLK_CFG_3 (CKSYS base 0x10000000 + 0x70,
// vendor mt_clkmgr_64.c CLK_CFG_3 / MUX_MSDC50_0: sel[19:16],
// pdn bit23; 6=200 MHz, 2=400 MHz, 1=800 MHz, all from MSDCPLL).
// 200/400 MHz selections are kept as-is. 800 MHz cannot reach the
// 400 kHz identification clock through the MSDC divider
// (800M/4 = 200M core, /255 ~= 784 kHz > 400 kHz), and any unknown
// selection is likewise unusable, so those are re-muxed to
// 200 MHz: set pdn, change sel, clear pdn (vendor clkmux
// disable/sel/enable ops). The PERI clock gate for MSDC0
// (MT_CG_PERI_MSDC30_0) is NOT touched: LK already enabled it
// (on-device probe showed CKSTB=1 before our init). Guarded to
// real MT6795 builds (`-DUART_MT6795`, never the fake-MMIO
// self-test); elsewhere defaults to 200 MHz. Preserves x19-x24.
// ------------------------------------------------------------
.global mmc_topckgen_hclk
.type mmc_topckgen_hclk, @function
mmc_topckgen_hclk:
#if defined(UART_MT6795) && !defined(MMC_SELFTEST)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    movz x19, #0x1000, lsl #16      // CKSYS base 0x10000000
    ldr w20, [x19, #0x70]           // CLK_CFG_3
    mov w9, w20
    lsr w9, w9, #16
    and w9, w9, #0xF                // MUX_MSDC50_0 sel[19:16]
    cmp w9, #6
    b.eq 2f                         // 200 MHz already selected
    cmp w9, #2
    b.ne 1f                         // not 400 MHz either: re-mux
    movz x0, #0x8400
    movk x0, #0x17D7, lsl #16        // 400 MHz
    b 3f
2:
    movz x0, #0xC200
    movk x0, #0x0BEB, lsl #16        // 200 MHz
    b 3f
1:  // 800 MHz or unknown: re-mux to 200 MHz (sel=6) glitch-free-ish:
    // vendor clkmux ops — disable (set pdn), sel RMW, enable (clr pdn).
    orr w20, w20, #(1 << 23)
    str w20, [x19, #0x70]
    bic w20, w20, #0xF0000
    mov w9, #6
    lsl w9, w9, #16
    orr w20, w20, w9
    bic w20, w20, #(1 << 23)
    str w20, [x19, #0x70]
    movz x0, #0xC200
    movk x0, #0x0BEB, lsl #16        // 200 MHz
3:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#else
    movz x0, #0xC200
    movk x0, #0x0BEB, lsl #16        // 200 MHz
    ret
#endif
.size mmc_topckgen_hclk, . - mmc_topckgen_hclk

// Record the mmc_init step about to run (see g_mmc_init_stage).
// On MT6795 the marker also draws the step code direct-to-frontbuffer
// (panel is the only output channel on hardware; #105/#137 diag).
#if defined(PLATFORM_MT6795) && defined(MMC_STAGE_NOTES)
.macro MMC_SET_STAGE n
    adrp x9, g_mmc_init_stage
    add x9, x9, :lo12:g_mmc_init_stage
    mov x10, #\n
    str x10, [x9]
    mov x0, #(0x100 + \n)
    bl mmc_stage_note
.endm
#elif defined(PLATFORM_MT6795)
.macro MMC_SET_STAGE n
    adrp x9, g_mmc_init_stage
    add x9, x9, :lo12:g_mmc_init_stage
    mov x10, #\n
    str x10, [x9]
    mov x0, #(0x100 + \n)
    bl mmc_stage_marker
.endm
#else
.macro MMC_SET_STAGE n
    adrp x9, g_mmc_init_stage
    add x9, x9, :lo12:g_mmc_init_stage
    mov x10, #\n
    str x10, [x9]
.endm
#endif

#ifdef PLATFORM_MT6795
// mmc_stage_marker(x0 = code) — magenta strip direct-to-frontbuffer:
// "MMC=" + 3 hex digits of code. Preserves x19-x24 (AAPCS callees).
.type mmc_stage_marker, @function
mmc_stage_marker:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    adrp x9, g_mmc_markers_on        // clean builds: markers off (no draws,
    add x9, x9, :lo12:g_mmc_markers_on
    ldr x9, [x9]
    cbz x9, 9f                       // direct-to-front draws corrupt the
    mov x19, x0                      // dashboard capture; see Makefile note
    mov x0, #0
    bl gui_fb_init
    mov x20, x0
    cbz x20, 9f
    mov x0, x20
    bl gui_fb_set_base
    mov x0, #24
    mov x1, #2040
    mov x2, #920
    mov x3, #120
    movz w4, #0x00FF
    movk w4, #0xFFFF, lsl #16        // magenta 0xFFFF00FF
    bl gui_fb_draw_rect
    mov x0, #40
    mov x1, #2070
    adr x2, msg_mmc_stage
    movz w3, #0
    movk w3, #0xFF00, lsl #16        // black text
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    mov x0, #250
    mov x1, #2070
    mov x2, x19
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    mov w6, #3
    bl gui_fb_draw_hex
    bl gui_fb_flush
9:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_stage_marker, . - mmc_stage_marker
msg_mmc_stage:
    .asciz "MMC="
msg_mmc_note_nl:
    .asciz "\r\n"

// mmc_stage_note(x0 = code) — ring-visible stage note (MMC_STAGE_NOTES
// diag builds): appends "MMC=<hex>\r\n" to the FB boot console and
// repaints the dashboard so the note is visible even if the next
// mmc_init step hangs. Preserves x19-x24 (AAPCS callees).
.type mmc_stage_note, @function
mmc_stage_note:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // stage code (0xE1.., 0x100+n)
    adr x0, msg_mmc_stage
    bl uart_puts
    mov x0, x19
    bl uart_puthex_min
    adr x0, msg_mmc_note_nl
    bl uart_puts
    bl fb_ui_render
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_stage_note, . - mmc_stage_note
#endif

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

    // #108/vendor probe order (sd.c msdc_drv_probe + init_hw):
    // select the MSDC50 clock source, set MODE, soft-reset,
    // disable card-detect + interrupts, zero pad tune, DDLSEL,
    // PATCH_BIT1/PATCH_BIT0, SDC_CFG (DTOC=3, SDIO, 1-bit bus),
    // then program the identification clock (400 kHz).
    // NOTE: no CKSYS/PERI-gate writes here beyond the mux select
    // in mmc_topckgen_hclk — LK already enabled the MSDC0 gate.
    bl mmc_topckgen_hclk
    mov x23, x0                      // hclk_hz (preserved across calls)
    adrp x9, g_mmc_diag_hclk
    add x9, x9, :lo12:g_mmc_diag_hclk
    str x0, [x9]
#ifdef PLATFORM_MT6795
    mov x0, #0xE1                    // topckgen returned
    bl mmc_stage_marker
#endif
#if defined(PLATFORM_MT6795) && defined(MMC_STAGE_NOTES)
    mov x0, #0xE1
    bl mmc_stage_note
#endif

    // MSDC_CFG: MODE=1 (SD/MMC), PIO=1, START_BIT=3 (RMW; other
    // fields — CKPDN=0 auto-gated clock — preserved).
    mov x0, #0x00                    // MSDC_CFG
    bl mmc_reg_read
    mov w1, w0
    orr w1, w1, #CFG_MODE
    orr w1, w1, #CFG_PIO
    orr w1, w1, #CFG_START_BIT
    mov x0, #0x00
    bl mmc_reg_write
#ifdef PLATFORM_MT6795
    mov x0, #0xE2                    // MSDC_CFG programmed
    bl mmc_stage_marker
#endif
#if defined(PLATFORM_MT6795) && defined(MMC_STAGE_NOTES)
    mov x0, #0xE2
    bl mmc_stage_note
#endif

    // Soft-reset controller+FIFO and clear latched events.
    bl mmc_hw_reset
#ifdef PLATFORM_MT6795
    mov x0, #0xE3                    // hw_reset returned
    bl mmc_stage_marker
#endif
#if defined(PLATFORM_MT6795) && defined(MMC_STAGE_NOTES)
    mov x0, #0xE3
    bl mmc_stage_note
#endif

    // Disable card detection (eMMC is fixed media).
    mov x0, #0x08                    // MSDC_PS
    bl mmc_reg_read
    bic w1, w0, #1                   // CDEN=0
    mov x0, #0x08
    bl mmc_reg_write

    // Disable all interrupts (polling-only driver) and clear latches.
    mov x0, #0x10                    // MSDC_INTEN
    mov w1, #0
    bl mmc_reg_write
    bl mmc_clear_status

    // Pad tune reset, then IOCON: 0, then DDLSEL=1 (vendor probe).
    mov x0, #0xEC                    // MSDC_PAD_TUNE
    mov w1, #0
    bl mmc_reg_write
    mov x0, #0x04                    // MSDC_IOCON
    mov w1, #8                       // DDLSEL (bit3)
    bl mmc_reg_write

    // PATCH_BIT1 = 0xFFFF00C9 (eMMC; vendor probe), PATCH_BIT0
    // bit30 (DETWR_CRCTMO: write-CRC timeout detection) set.
    mov x0, #0xB4                    // MSDC_PATCH_BIT1
    movz w1, #0x00C9
    movk w1, #0xFFFF, lsl #16
    bl mmc_reg_write
    mov x0, #0xB0                    // MSDC_PATCH_BIT0
    bl mmc_reg_read
    movz w1, #0x4000, lsl #16        // bit30
    orr w1, w0, w1
    mov x0, #0xB0
    bl mmc_reg_write

    // SDC_CFG: DTOC=3 (bits31:24), SDIO set (bit19, vendor probe),
    // BUSWIDTH=0 (1-bit throughout; legacy SDR timing <=25 MHz).
    mov x0, #0x30                    // SDC_CFG
    movz w1, #0x0308, lsl #16        // (3<<24) | (1<<19)
    bl mmc_reg_write

    // Store block size (SDC_CMD BLKSZ field carries 512 per command).
    adrp x19, g_mmc_block_size
    add x19, x19, :lo12:g_mmc_block_size
    mov w20, #MMC_BLOCK_SIZE
    str w20, [x19]

    // Identification clock: 400 kHz (vendor HOST_MIN_MCLK class).
    mov x0, x23                      // hclk_hz
    movz x1, #0x1A80
    movk x1, #0x0006, lsl #16        // 400 kHz identification clock
    bl mmc_clock_set_div
    cbnz x0, init_fail

    MMC_SET_STAGE 1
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
    mov x0, #0x40                    // SDC_RESP0
    bl mmc_reg_read
    // Check voltage acceptance (bits 8-11 = VHS, bits 0-7 = check pattern)
    // We just continue

    // ACMD41: SD_SEND_OP_COND (with HCS=1 for SDHC/SDXC)
    // First CMD55 (APP_CMD) with RCA=0
    // Actually for eMMC we use CMD1, not ACMD41. Try CMD1 first.
    // Standard eMMC initialization uses CMD1 (SEND_OP_COND)

    MMC_SET_STAGE 2
    mov w24, #100                    // bounded 100 * 10 ms = 1 s timeout
1:  // CMD1 loop: send OCR until card is ready (bit 31 = 1)
#ifdef PLATFORM_MT6795
    mov w9, #100
    sub w9, w9, w24                  // iterations done (0..99)
    orr x0, x9, #0x200               // progress code 0x200+iter
    bl mmc_stage_marker
#endif
    mov x0, #CMD1
    movz w1, #0x8000
    movk w1, #0x40FF, lsl #16        // HCS (bit30) | voltage window
                                     // 2.7-3.6V (bits23:16) = 0x40FF8000
    mov x2, #RSP_R3
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    mov x0, #0x40                    // SDC_RESP0 (OCR)
    bl mmc_reg_read
    adrp x9, g_mmc_diag_aux
    add x9, x9, :lo12:g_mmc_diag_aux
    str x0, [x9]                     // diag: keep last OCR seen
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

    MMC_SET_STAGE 3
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

    MMC_SET_STAGE 4
    // CMD3: SET_RELATIVE_ADDR (assign RCA=1)
    mov x0, #CMD3
    mov x1, #0x00010000              // RCA = 1 << 16
    mov x2, #RSP_R1
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    // eMMC RCA is fixed at 1 by the spec (CMD3 takes no address
    // argument on MMC; the SD-style RCA-in-response does not apply).
    // The old code stored RESP0[31:16] (R1 status bits) here.
    adrp x19, g_mmc_rca
    add x19, x19, :lo12:g_mmc_rca
    mov w20, #1
    str w20, [x19]

    MMC_SET_STAGE 5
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

    MMC_SET_STAGE 6
    // CMD7: SELECT_CARD (RCA=1)
    mov x0, #CMD7
    mov x1, #0x00010000
    mov x2, #RSP_R1B
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    MMC_SET_STAGE 7
    // Raise the bus clock to 25 MHz (legacy SDR maximum) now that
    // identification is done at 400 kHz (vendor msdc_set_mclk on
    // ios.clock change; data transfers never exceed this here).
    mov x0, x23                      // hclk_hz
    movz x1, #0x7840
    movk x1, #0x017D, lsl #16        // 25 MHz bus clock
    bl mmc_clock_set_div
    cbnz x0, init_fail

    // Record the negotiated transfer mode (#30): bus width is 1 (this
    // driver never programs 4/8-bit; a future upgrade updates it).
    // The clock word is recorded by mmc_clock_set_div from the
    // programmed divider (hclk/(4*div)) — not hardcoded here.
    adrp x9, g_mmc_bus_width
    add x9, x9, :lo12:g_mmc_bus_width
    mov x10, #1
    str x10, [x9]

    MMC_SET_STAGE 8
    // CMD16: SET_BLOCKLEN (512)
    mov x0, #CMD16
    mov x1, #MMC_BLOCK_SIZE
    mov x2, #RSP_R1
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    cbnz x0, init_fail

    // Mark initialized (capacity was already stored above; the old
    // store-to-wrong-symbol + re-store dance is gone).
    adrp x19, g_mmc_initialized
    add x19, x19, :lo12:g_mmc_initialized
    mov x20, #1
    str x20, [x19]

    MMC_SET_STAGE 9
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
    mov x19, x0                      // rc (x19 is dead by here)
    // Snapshot controller state for the boot console diag (#105 on-device):
    // MSDC_CFG (clock/divider state) + SDC_STS (busy flags at death).
    mov x0, #0x00                    // MSDC_CFG
    bl mmc_reg_read
    adrp x9, g_mmc_diag_cfg
    add x9, x9, :lo12:g_mmc_diag_cfg
    str x0, [x9]
    mov x0, #0x3C                    // SDC_STS
    bl mmc_reg_read
    adrp x9, g_mmc_diag_sts
    add x9, x9, :lo12:g_mmc_diag_sts
    str x0, [x9]
    adrp x9, g_mmc_last_error
    add x9, x9, :lo12:g_mmc_last_error
    str x19, [x9]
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

    // Refuse a request past the card capacity when it is known (#30).
    // An unparsed capacity (0) disables the check rather than blocking
    // every transfer on a bad CSD.
    adrp x22, g_mmc_capacity_blocks
    add x22, x22, :lo12:g_mmc_capacity_blocks
    ldr x23, [x22]
    cbz x23, read_range_ok
    cmp x19, x23
    b.hs read_fail_range
    sub x9, x23, x19                 // blocks left from lba
    cmp x21, x9
    b.hi read_fail_range
read_range_ok:

#ifdef MMC_SELFTEST
    // Keep fault-injection cases on their established PIO path. Only the
    // aligned global 1 MiB round-trip buffers exercise descriptor DMA.
    adrp x9, g_mmc_test_wbuf
    add x9, x9, :lo12:g_mmc_test_wbuf
    cmp x20, x9
    b.eq read_dma_prepare
    adrp x9, g_mmc_test_rbuf
    add x9, x9, :lo12:g_mmc_test_rbuf
    cmp x20, x9
    b.ne read_dma_skip
read_dma_prepare:
#endif
    // Prepare descriptor DMA when the destination is low, contiguous DRAM.
    adrp x9, g_mmc_block_size
    add x9, x9, :lo12:g_mmc_block_size
    ldr w1, [x9]
    mul x1, x1, x21
    mov x0, x20
    mov x2, #1                       // read: device writes memory
    bl mmc_dma_prepare
    mov x23, x0                      // 1=DMA prepared, 0=PIO fallback
#ifdef MMC_SELFTEST
    b read_dma_ready
read_dma_skip:
    mov x23, #0
read_dma_ready:
#endif

    // #108: SDC_BLK_NUM is programmed BEFORE the data command
    // (vendor sets the block count ahead of CMD17/18/24/25; the
    // BLKSZ field in SDC_CMD alone does not count blocks).
    mov x0, #0x50                    // SDC_BLK_NUM
    mov x1, x21
    bl mmc_reg_write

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
    mov x0, #0x40                    // SDC_RESP0 (R1)
    bl mmc_reg_read
    movz w22, #0xFF78, lsl #16       // R1_PERMANENT_MASK
    and w22, w0, w22
    cbz w22, read_pio
    mov x24, #EIO
    b read_once_stop_fail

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
    mov x0, #0x40                    // SDC_RESP0 (R1)
    bl mmc_reg_read
    movz w22, #0xFF78, lsl #16       // R1_PERMANENT_MASK
    and w22, w0, w22
    cbnz w22, read_r1_perm_single

read_pio:
    cbz x23, read_pio_cpu
    bl mmc_dma_finish
    cmp x0, #0
    b.gt read_ok
    mov x24, x0
    cmp x21, #1
    b.eq read_fail_rc
    b read_once_stop_fail
read_pio_cpu:
    // A failed DMA attempt may have left partial data; recovery resets the
    // controller/card before the retry wrapper starts another attempt.
    // One PIO transfer for the whole request (count*512 bytes);
    // XFER_COMPL then covers the full multi-block transfer (#108).
    mov x0, x20                      // buffer
    adrp x1, g_mmc_block_size
    add x1, x1, :lo12:g_mmc_block_size
    ldr w1, [x1]
    mul x1, x1, x21                  // size = count * block_size
    bl mmc_pio_read_block
    cmp x0, #0
    b.gt read_ok
    mov x24, x0                      // classified rc (-EILSEQ/-ETIMEDOUT)
    cmp x21, #1
    b.eq read_fail_rc
    b read_once_stop_fail            // stop the streaming transfer first

read_ok:
    cmp x21, #1
    b.eq read_ok_single
    // Explicit CMD12 stop (no autocmd12 in this driver).
    mov x0, #CMD12
    mov x1, #0
    mov x2, #RSP_R1B
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    // Ignore CMD12 errors
    mov x0, x21                      // return count
    b read_done

read_ok_single:
    mov x0, #1                       // 1 block read
    b read_done

read_fail_rc:
    mov x0, x24
    b read_done

read_done:
    mov x24, x0
    adrp x9, g_mmc_dma_active
    add x9, x9, :lo12:g_mmc_dma_active
    ldar x10, [x9]
    cbz x10, 1f
    bl mmc_dma_cancel
1:  mov x0, x24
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
read_fail_range:
    mov x0, #ERANGE                  // permanent: request past capacity (#30)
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

    // Refuse a write past the card capacity when known (#30): the
    // driver only ever writes the explicit lba/count window, and an
    // out-of-range request must fail before any command is issued.
    adrp x22, g_mmc_capacity_blocks
    add x22, x22, :lo12:g_mmc_capacity_blocks
    ldr x23, [x22]
    cbz x23, write_range_ok
    cmp x19, x23
    b.hs write_fail_range
    sub x9, x23, x19
    cmp x21, x9
    b.hi write_fail_range
write_range_ok:

#ifdef MMC_SELFTEST
    adrp x9, g_mmc_test_wbuf
    add x9, x9, :lo12:g_mmc_test_wbuf
    cmp x20, x9
    b.ne write_dma_skip
#endif
    adrp x9, g_mmc_block_size
    add x9, x9, :lo12:g_mmc_block_size
    ldr w1, [x9]
    mul x1, x1, x21
    mov x0, x20
    mov x2, #0                       // write: memory -> device
    bl mmc_dma_prepare
    mov x23, x0
#ifdef MMC_SELFTEST
    b write_dma_ready
write_dma_skip:
    mov x23, #0
write_dma_ready:
#endif

    // #108: SDC_BLK_NUM before the data command (see read path).
    mov x0, #0x50                    // SDC_BLK_NUM
    mov x1, x21
    bl mmc_reg_write

    // Choose command: CMD24 for single, CMD25 for multi
    cmp x21, #1
    beq write_single

    // Multi-block write: CMD25
    mov x0, #CMD25
    mov x1, x19                      // LBA
    mov x2, #RSP_R1
    mov x3, #1                       // with_data
    mov x4, #0                       // write
    bl mmc_send_cmd
    cbnz x0, write_done              // classified rc preserved (#103)

    // R1 permanent-error check (#103), as in the read path.
    mov x0, #0x40                    // SDC_RESP0 (R1)
    bl mmc_reg_read
    movz w22, #0xFF78, lsl #16       // R1_PERMANENT_MASK
    and w22, w0, w22
    cbz w22, write_pio
    mov x24, #EIO
    b write_once_stop_fail

write_single:
    // CMD24: WRITE_SINGLE_BLOCK
    mov x0, #CMD24
    mov x1, x19                      // LBA
    mov x2, #RSP_R1
    mov x3, #1                       // with_data
    mov x4, #0                       // write
    bl mmc_send_cmd
    cbnz x0, write_done              // classified rc preserved (#103)

    // R1 permanent-error check (#103), as in the read path.
    mov x0, #0x40                    // SDC_RESP0 (R1)
    bl mmc_reg_read
    movz w22, #0xFF78, lsl #16       // R1_PERMANENT_MASK
    and w22, w0, w22
    cbnz w22, write_r1_perm_single

write_pio:
    cbz x23, write_pio_cpu
    bl mmc_dma_finish
    cmp x0, #0
    b.gt write_ok
    mov x24, x0
    cmp x21, #1
    b.eq write_fail_rc
    b write_once_stop_fail
write_pio_cpu:
    // One PIO transfer for the whole request (count*512 bytes);
    // FIFO-space handling lives in mmc_pio_write_block (#108 —
    // the old stub poll of FIFOCS bit1 is gone).
    mov x0, x20                      // buffer
    adrp x1, g_mmc_block_size
    add x1, x1, :lo12:g_mmc_block_size
    ldr w1, [x1]
    mul x1, x1, x21                  // size = count * block_size
    bl mmc_pio_write_block
    cmp x0, #0
    b.gt write_ok
    mov x24, x0                      // classified rc (-EILSEQ/-ETIMEDOUT)
    cmp x21, #1
    b.eq write_fail_rc
    b write_once_stop_fail           // stop the streaming transfer first

write_ok:
    cmp x21, #1
    b.eq write_ok_single
    // Explicit CMD12 stop (no autocmd12 in this driver).
    mov x0, #CMD12
    mov x1, #0
    mov x2, #RSP_R1B
    mov x3, #0
    mov x4, #0
    bl mmc_send_cmd
    // Ignore CMD12 errors
    mov x0, x21                      // return count
    b write_done

write_ok_single:
    mov x0, #1                       // 1 block written
    b write_done

write_fail_rc:
    mov x0, x24
    b write_done

write_done:
    mov x24, x0
    adrp x9, g_mmc_dma_active
    add x9, x9, :lo12:g_mmc_dma_active
    ldar x10, [x9]
    cbz x10, 1f
    bl mmc_dma_cancel
1:
    mov x0, x24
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
write_fail_range:
    mov x0, #ERANGE                  // permanent: request past capacity (#30)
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
// mmc_pio_write_block(buffer, size) -> x0 (bytes written or <0 error)
// #108: vendor-style PIO transmit — fill MSDC_TXDATA while
// MSDC_FIFOCS TXCNT (bytes in the 128 B FIFO) leaves room,
// watching MSDC_INT DATCRCERR/DATTMO, then wait for XFER_COMPL
// (mmc_wait_data_done) for the whole transfer. Bounded by
// DATA_TIMEOUT_MS of no-progress polling.
// ------------------------------------------------------------
.global mmc_pio_write_block
.type mmc_pio_write_block, @function
mmc_pio_write_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // src pointer (advances)
    mov x20, x1                      // remaining bytes
    mov x22, x1                      // total size (return value)
    mov x21, #DATA_TIMEOUT_MS        // no-progress budget (ms)
    cbz x20, pio_write_xfer

pio_write_loop:
    // Data-phase errors first (latched in MSDC_INT).
    mov x0, #0x0C                    // MSDC_INT
    bl mmc_reg_read
    tbnz w0, #15, pio_write_crc      // DATCRCERR
    tbnz w0, #14, pio_write_tmo      // DATTMO
    cbz x20, pio_write_xfer          // all bytes pushed to the FIFO
    mov x0, #0x14                    // MSDC_FIFOCS
    bl mmc_reg_read
    mov x9, x0
    lsr x9, x9, #16
    and x9, x9, #0xFF                // TXCNT (bytes)
    mov x10, #128
    sub x9, x10, x9                  // free bytes in the 128 B FIFO
    cbz x9, pio_write_poll
    cmp x9, x20
    csel x9, x9, x20, ls             // chunk = min(free, remaining)
    lsr x9, x9, #2                   // whole words
    cbz x9, pio_write_poll
    mov x23, x9                      // words this chunk
pio_write_word:
    ldr w1, [x19], #4
    mov x0, #0x18                    // MSDC_TXDATA
    bl mmc_reg_write
    sub x20, x20, #4
    subs x23, x23, #1
    b.ne pio_write_word
    b pio_write_loop

pio_write_poll:
#ifdef PLATFORM_MT6795
    mov x0, #1                     // 1 ms cooperative sleep
    bl task_sleep
#else
    mov x0, #1000                  // 1 ms busy spin (QEMU fast path)
    bl udelay
#endif
    subs x21, x21, #1
    b.ne pio_write_loop
    mov x0, #ETIMEDOUT
    b pio_write_done

pio_write_xfer:
    mov x0, #DATA_TIMEOUT_MS
    bl mmc_wait_data_done
    cbnz x0, pio_write_done
    mov x0, x22                      // return bytes written
    b pio_write_done

pio_write_crc:
    mov x0, #0x0C
    movz w1, #INT_DAT_MASK
    bl mmc_reg_write                 // W1C: clear data events
    mov x0, #EILSEQ
    b pio_write_done

pio_write_tmo:
    mov x0, #0x0C
    movz w1, #INT_DAT_MASK
    bl mmc_reg_write
    mov x0, #ETIMEDOUT

pio_write_done:
    ldp x23, x24, [sp], #16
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

    // #30 transfer mode: bus width and bus clock (recorded in mmc_init)
    adr x0, msg_bus
    bl uart_puts
    adrp x19, g_mmc_bus_width
    add x19, x19, :lo12:g_mmc_bus_width
    ldr x0, [x19]
    bl uart_putdec
    adr x0, msg_bus_bits
    bl uart_puts
    adrp x19, g_mmc_clock_hz
    add x19, x19, :lo12:g_mmc_clock_hz
    ldr x0, [x19]
    bl uart_putdec
    adr x0, msg_hz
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

    .align 4                       // code after .asciz data: keep bl targets aligned
.global mmc_fault_selftest
.type mmc_fault_selftest, @function
mmc_fault_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    sub sp, sp, #4096                // read buf [sp,2048) (4-block case5)
                                     // + write buf [sp+2048,2560)
    mov x20, sp                      // read buffer
    add x21, sp, #2048               // write buffer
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
    // Known capacity for the #30 bounds check (8192 blocks = 4 MiB).
    adrp x9, g_mmc_capacity_blocks
    add x9, x9, :lo12:g_mmc_capacity_blocks
    mov x10, #8192
    str x10, [x9]

    // ---- case 1: CRC twice then ok (read) ----
    mov x0, #1
    mov x1, #2
    bl mmc_fake_reset
    mov x0, #8
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    mov x22, x0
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
    mov x0, x22
    bl uart_puthex
    adrp x0, g_mmc_retry_count
    add x0, x0, :lo12:g_mmc_retry_count
    ldr x0, [x0]
    bl uart_putdec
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

    // ---- case 9: out-of-range write refused, no command issued ----
    mov x0, #0
    mov x1, #0
    bl mmc_fake_reset
    mov x0, #8189                    // capacity 8192: 8189+4 overruns
    mov x1, x21
    mov x2, #4
    bl mmc_write_block
    cmp x0, #ERANGE
    b.ne cs9_bad
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    ldr x9, [x9]
    cbnz x9, cs9_bad
    adr x0, msg_cs9_ok
    bl uart_puts
    b cs9_done
cs9_bad:
    adr x0, msg_cs9_bad
    bl uart_puts
    add x19, x19, #1
cs9_done:

    // ---- case 10: 1 MiB multi-block write -> read round-trip (#30) ----
    mov x0, #0
    mov x1, #0
    bl mmc_fake_reset
    adrp x9, g_mmc_dma_disabled
    add x9, x9, :lo12:g_mmc_dma_disabled
    str xzr, [x9]
    // Pattern: byte i = i & 0xFF, so any dropped/swapped word shows.
    adrp x9, g_mmc_test_wbuf
    add x9, x9, :lo12:g_mmc_test_wbuf
    mov x10, #0
1:  strb w10, [x9, x10]
    add x10, x10, #1
    mov x11, #(1 << 20)
    cmp x10, x11
    b.ne 1b
    mov x0, #0                       // lba 0
    adrp x1, g_mmc_test_wbuf
    add x1, x1, :lo12:g_mmc_test_wbuf
    mov x2, #2048                    // 1 MiB
    adrp x9, g_mmc_dma_prepare_count
    add x9, x9, :lo12:g_mmc_dma_prepare_count
    ldr x23, [x9]
    bl mmc_write_block
    cmp x0, #2048
    b.ne cs10_write_bad
    mov x0, #0
    adrp x1, g_mmc_test_rbuf
    add x1, x1, :lo12:g_mmc_test_rbuf
    mov x2, #2048
    bl mmc_read_block
    cmp x0, #2048
    b.ne cs10_read_bad
    adrp x9, g_mmc_dma_prepare_count
    add x9, x9, :lo12:g_mmc_dma_prepare_count
    ldr x9, [x9]
    add x23, x23, #2
    cmp x9, x23                      // both 1 MiB directions prepared DMA
    b.lo cs10_dma_bad
    adrp x9, g_mmc_test_wbuf
    add x9, x9, :lo12:g_mmc_test_wbuf
    adrp x10, g_mmc_test_rbuf
    add x10, x10, :lo12:g_mmc_test_rbuf
    mov x11, #0
2:  ldrb w12, [x9, x11]
    ldrb w13, [x10, x11]
    cmp w12, w13
    b.ne cs10_data_bad
    add x11, x11, #1
    mov x14, #(1 << 20)
    cmp x11, x14
    b.ne 2b
    adrp x9, g_mmc_fake_cmd_count
    add x9, x9, :lo12:g_mmc_fake_cmd_count
    ldr x9, [x9]
    cmp x9, #2                       // one CMD25 + one CMD18
    b.ne cs10_cmd_bad
    adr x0, msg_cs10_ok
    bl uart_puts
    b cs10_done
cs10_bad:
    adr x0, msg_cs10_bad
    bl uart_puts
    add x19, x19, #1
    b cs10_done
cs10_write_bad:
    adr x0, msg_cs10_write_bad
    bl uart_puts
    add x19, x19, #1
    b cs10_done
cs10_read_bad:
    adr x0, msg_cs10_read_bad
    bl uart_puts
    add x19, x19, #1
    b cs10_done
cs10_dma_bad:
    adr x0, msg_cs10_dma_bad
    bl uart_puts
    add x19, x19, #1
    b cs10_done
cs10_data_bad:
    adr x0, msg_cs10_data_bad
    bl uart_puts
    add x19, x19, #1
    b cs10_done
cs10_cmd_bad:
    adr x0, msg_cs10_cmd_bad
    bl uart_puts
    add x19, x19, #1
cs10_done:

    cmp x19, #0
    b.ne cs_fail
    adr x0, msg_mmcst_pass
    bl uart_puts
    b cs_done
cs_fail:
    adr x0, msg_mmcst_fail
    bl uart_puts
cs_done:
    add sp, sp, #4096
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
msg_cs9_ok:  .asciz "MMC-SELFTEST: case9 range-refused ok\r\n"
msg_cs9_bad: .asciz "MMC-SELFTEST: case9 FAIL\r\n"
msg_cs10_ok: .asciz "MMC-SELFTEST: case10 1MiB-round-trip ok\r\n"
msg_cs10_bad: .asciz "MMC-SELFTEST: case10 FAIL\r\n"
msg_cs10_write_bad: .asciz "MMC-SELFTEST: case10 write failed\r\n"
msg_cs10_read_bad: .asciz "MMC-SELFTEST: case10 read failed\r\n"
msg_cs10_dma_bad: .asciz "MMC-SELFTEST: case10 DMA not prepared\r\n"
msg_cs10_data_bad: .asciz "MMC-SELFTEST: case10 data mismatch\r\n"
msg_cs10_cmd_bad: .asciz "MMC-SELFTEST: case10 command count\r\n"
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
msg_bus:
    .asciz "MMC: bus = "
msg_bus_bits:
    .asciz "-bit, clock = "
msg_hz:
    .asciz " Hz\r\n"
msg_last_err:
    .asciz "MMC: last_error = "
msg_retries:
    .asciz "MMC: retries = "
msg_crlf:
    .asciz "\r\n"
