# MT6795 eMMC (MSDC0) driver — issue #29

Status: implemented (single-block PIO read, no DMA).

## Register map

MSDC0 base = `0x11230000` (size `0x10000` = 64 KiB). Source: stock DTB `reg = <0x11230000 0x10000>`.

| Offset | Register | Description |
|---|---|---|
| 0x000 | MSDC_CFG | Config |
| 0x004 | MSDC_IOCON | IO configuration (pin pull-ups) |
| 0x008 | MSDC_PS | Power save |
| 0x00C | MSDC_INT | Interrupt status |
| 0x010 | MSDC_INTEN | Interrupt enable |
| 0x014 | MSDC_FIFOCS | FIFO control/status |
| 0x018 | MSDC_TXDATA | TX data port (write) |
| 0x01C | MSDC_RXDATA | RX data port (read) |
| 0x020 | SDC_CFG | SD config |
| 0x024 | SDC_CMD | SD command |
| 0x028 | SDC_ARG | SD argument |
| 0x02C | SDC_STS | SD status |
| 0x030 | SDC_RESP0 | Response 0 |
| 0x034 | SDC_RESP1 | Response 1 |
| 0x038 | SDC_RESP2 | Response 2 |
| 0x03C | SDC_RESP3 | Response 3 |
| 0x040 | SDC_BLK_NUM | Block count |
| 0x044 | SDC_CSTS | Card status |
| 0x048 | SDC_CSTS_EN | Card status enable |
| 0x04C | MSDC_DMA_CFG | DMA config |
| 0x050 | MSDC_DMA_SA | DMA start address |
| 0x054 | MSDC_DMA_CA | DMA current address |
| 0x058 | MSDC_DMA_CTRL | DMA control |
| 0x05C | MSDC_DMA_LEN | DMA length |
| 0x060 | MSDC_PATCH_BIT | Patch bit (MT6572+) |
| 0x064 | MSDC_DAT_RDDLY | Data read delay |
| 0x068 | MSDC_DAT_WRDLY | Data write delay |
| 0x070 | MSDC_PAD_TUNE | Pad tune |
| 0x074 | MSDC_DAT_RDDLY1 | Data read delay 1 |
| 0x078 | MSDC_DAT_RDDLY2 | Data read delay 2 |
| 0x080 | MSDC_HW_DBG | HW debug |
| 0x084 | MSDC_VERSION | Version register |
| 0x088 | MSDC_ECO_VER | ECO version |
| 0x0F0 | MSDC_PAD_TUNE0 | Pad tune 0 (MT6795+) |
| 0x0F4 | MSDC_PAD_TUNE1 | Pad tune 1 |
| 0x0FC | MSDC_DAT_RDDLY3 | Data read delay 3 |
| 0x100 | MSDC_HS400_DLY | HS400 delay |
| 0x104 | MSDC_HS400_DLY1 | HS400 delay 1 |

Source: Linux kernel `drivers/mmc/host/mtk-mmc/sd.h`, `mtk_mmc.h` (MT6795 compatible).

## Initialization sequence

`mmc_init()` implements the standard eMMC initialization per JEDEC/JESD84:

1. **Software reset** MSDC_CFG.RST
2. **Pin pull-ups** MSDC_IOCON.PU_CMD | PU_DAT | PU_DAT0 | PU_DAT1
3. **PIO mode** MSDC_CFG.PIO = 1
4. **Block size** SDC_CFG = 512
5. **CMD0** GO_IDLE_STATE
6. **CMD8** SEND_IF_COND (voltage check)
7. **CMD1** SEND_OP_COND loop with HCS=1 until busy bit (31) = 1
8. **CMD2** ALL_SEND_CID → store CID (128 bits)
9. **CMD3** SET_RELATIVE_ADDR (RCA = 1)
10. **CMD9** SEND_CSD → parse capacity
11. **CMD7** SELECT_CARD (RCA = 1)
12. **CMD16** SET_BLOCKLEN = 512

Capacity parsed from CSD v2 (CSD_STRUCTURE=1):
- C_SIZE at bits [69:48], capacity = (C_SIZE + 1) × 512 KB
- Blocks = capacity / 512

## Public API

| Function | Signature | Description |
|---|---|---|
| `mmc_init()` | `x0 = 0 ok, <0 error` | Full initialization, stores CID/CSD/capacity/RCA |
| `mmc_read_block(lba, buf, count)` | `x0 = blocks read, <0 error` | Single-block PIO read (count must be 1) |
| `mmc_print_info()` | — | Dumps CID, CSD, capacity via UART |

## Internal helpers

- `mmc_reg_read(offset)`, `mmc_reg_write(offset, val)`
- `mmc_send_cmd(cmd, arg, resp_type, with_data, rw)`
- `mmc_wait_cmd_done(timeout_ms)`, `mmc_wait_data_done(timeout_ms)`
- `mmc_pio_read_block(buf, size)` — reads from MSDC_RXDATA FIFO

## Timeouts

- Command: 100 ms
- Data: 500 ms
- Init loop: 1 s total

All timeouts use `udelay()` (generic timer). Errors return negative codes instead of hanging.

## Testing

On hardware (MT6795):
```
make PLATFORM=mt6795 build
# Flash to boot partition, boot device
# UART should show:
# MMC: initializing MSDC0 at 0x11230000
# MMC: CID = XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX
# MMC: CSD = XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX
# MMC: capacity = N blocks (512B)
# MMC: capacity = M MB
```

LBA0 should contain the GPT header (signature `EFI PART`).

On QEMU: driver is excluded from build (no MSDC at 0x11230000 in virt machine).

## Next steps

- #30: multi-block read/write + error recovery
- #31: GPT parser
- #32: stage 1/2 split with CRC
- #34: AINA-FS on eMMC