# MT6795 eMMC (MSDC0) driver — issue #29, multi-block #30, error recovery #103, register-map fix #108

Status: implemented (single + multi-block PIO read/write with a guarded
descriptor-DMA path and PIO fallback),
with classified errors and bounded retries (#103). **Hardware
verification of the #108 register-map rewrite is pending** — the
device still needs a reflash + two-boot expdb dump (see Testing).

## Register map (MT6795 silicon generation)

MSDC0 base = `0x11230000` (size `0x10000` = 64 KiB). Source: stock DTB
`reg = <0x11230000 0x10000>`; offsets/bits from the vendor MT6795
kernel trees (`drivers/misc/mediatek/mmc-host/mt6795/mt_sd.h`, identical
in Xmister/MediaTek-HelioX10-Kernel and ibilux/android_kernel_xiaomi_hermes,
cross-checked against upstream Linux `mtk-sd.c`).

| Offset | Register | Description |
|---|---|---|
| 0x00 | MSDC_CFG | Config/clock: MODE[0], CKPDN[1], RST[2] (self-clearing), PIO[3], CKDRVEN[4], BV18SDT[5], CKSTB[7] (RO), CKDIV[15:8], CKMOD[17:16] (W1C field; 0=divisor), HS400[18], START_BIT[20:19], SCLK_STOP_DDR[21] |
| 0x04 | MSDC_IOCON | IO configuration (DDLSEL bit3) |
| 0x08 | MSDC_PS | Power/status: CDEN[0], DAT0 busy bit16, CMD busy bit24, CDSTS[1] |
| 0x0C | MSDC_INT | Latched events, write-1-to-clear: ACMDRDY3, ACMDTMO4, ACMDCRCERR5, CMDRDY8, CMDTMO9, RSPCRCERR10, XFER_COMPL12, DATTMO14, DATCRCERR15 |
| 0x10 | MSDC_INTEN | Interrupt enable (DMA data/error sources enabled per transfer) |
| 0x14 | MSDC_FIFOCS | FIFO counts: RXCNT[7:0] bytes, TXCNT[23:16] bytes, CLR[31] (self-clearing) |
| 0x18 | MSDC_TXDATA | TX data port (write) |
| 0x1C | MSDC_RXDATA | RX data port (read) |
| 0x30 | SDC_CFG | SD config: INSWKUP[1], BUSWIDTH[17:16], SDIO[19], SDIOIDE[20], DTOC[31:24] |
| 0x34 | SDC_CMD | Command (`rawcmd`, see below; the write starts the command) |
| 0x38 | SDC_ARG | Command argument (written before SDC_CMD) |
| 0x3C | SDC_STS | Busy status, read-only: SDCBUSY[0], CMDBUSY[1] |
| 0x40 | SDC_RESP0 | Response 0 |
| 0x44 | SDC_RESP1 | Response 1 |
| 0x48 | SDC_RESP2 | Response 2 |
| 0x4C | SDC_RESP3 | Response 3 |
| 0x50 | SDC_BLK_NUM | Block count for data commands (set before CMD17/18/24/25) |
| 0x58 | SDC_CSTS | Card status |
| 0x60 | SDC_DCRC_STS | Data CRC status |
| 0x90 | MSDC_DMA_SA | DMA start address |
| 0x98 | MSDC_DMA_CTRL | DMA control |
| 0x9C | MSDC_DMA_CFG | DMA config |
| 0xA8 | MSDC_DMA_LEN | DMA transfer length |
| 0xB0 | MSDC_PATCH_BIT0 | Patch bit 0 (driver sets bit30 DETWR_CRCTMO) |
| 0xB4 | MSDC_PATCH_BIT1 | Patch bit 1 (`0xFFFF00C9` for eMMC) |
| 0xEC | MSDC_PAD_TUNE | Pad tune (vendor probe writes 0) |

> **#108 root cause:** the driver previously used the legacy
> MT6572-generation map (SDC at 0x20, event bits latched in SDC_STS,
> `PATCH_BIT` at 0x60, `CKPDN`/`CKSTB`/`RST`/`PIO` at wrong bit
> positions). On MT6795 silicon every `SDC_CMD` write hit a reserved
> offset and the clock divider was never programmed, so CMD0 timed
> out. The `PATCH_BIT=0` reading at 0x60 in the LK left-over probe was
> a red herring — on this silicon 0x60 is `SDC_DCRC_STS` and LK leaves
> it 0 while booting eMMC fine. Vendor `PATCH_BIT0` is at 0xB0.

`SDC_CMD` (`rawcmd`, vendor `msdc_command_start`):

```
opcode | rsptyp<<7 | blksz<<16 | dtype<<11 | rw<<13 | stop<<14
rsptyp: NONE=0 R1=1 R2=2 R3=3 R4=4 R1b=7
dtype:  CMD17/24 => 1 (single), CMD18/25 => 2 (multi); rw=1 means write
CMD12: stop bit set, blksz field cleared
```

## Clocking (#108)

The MSDC0 source clock comes from TOPCKGEN `CLK_CFG_3`
(CKSYS `0x10000000` + `0x70`), mux `MUX_MSDC50_0` sel[19:16]:
6 = 200 MHz, 2 = 400 MHz, 1 = 800 MHz (all from MSDCPLL; board files
in both vendor trees select 200 MHz). `mmc_topckgen_hclk()` keeps a
200/400 MHz selection; 800 MHz cannot reach the 400 kHz identification
clock through the divider (800M/4 = 200M core, /255 ≈ 784 kHz), so an
800 MHz (or unknown) selection is re-muxed to 200 MHz
(pdn bit23 set → sel RMW → pdn cleared, mirroring the vendor clkmux
disable/sel/enable ops). The PERI clock gate for MSDC0 is **not**
touched — LK already enabled it (on-device probe showed CKSTB=1 in
the LK left-over MSDC_CFG `0x003A0099` before our init).

Divider (vendor `msdc_set_mclk` mode 0): `sclk = (hclk/4)/div` with
`div = ceil(hclk/(4·target_hz))` (min 1). The driver programs
`MSDC_CFG.CKDIV/CKMOD/HS400` (mask bits[18:8] = `0x7FF00`, CKMOD=0
divisor mode), polls CKSTB bounded (failure tolerated per vendor —
CMD0 classifies a dead clock), retries once with div+1 (vendor quirk),
and finishes with `mmc_hw_reset()`. Identification runs at 400 kHz;
after CMD9 the bus is raised to 25 MHz (legacy SDR maximum; the bus
stays 1-bit throughout, `BUSWIDTH=0`. DMA is selected only for validated
low-DRAM buffers; other buffers retain the PIO path).

> **On-device bug found 2026-12-10 (#105/#137):** the divider clamp
> used `csinc x22, xzr, x22, eq`, whose non-zero path takes Rn (xzr)
> — zeroing the divider. Identification then ran at hclk/4 (~50 MHz)
> and the real eMMC never answered (the QEMU stub/fake-MMIO tests
> cannot see a clock value). Fixed to a compare/branch clamp; with
> the fix, `mmc_init` completes on hardware (stage 9, `rc=0`, OCR
> `0xC0FF8000`, hclk 200 MHz — see Testing).

### Kernel-tree cross-check (2026-12-13)

The LineageOS MT6795 tree (`docs/hardware/lineage-kernel.md` §4) confirms
the map above and adds, reference-only unless noted:

- HS400/DDR divider modes use the legacy formula then **register
  div = computed >> 1** (both-edge), `CKMOD=2` DDR / `3` HS400
  (`sd.c:2176-2196`). We stay in mode 0 (legacy SDR) — no change.
- CKSTB programming: poll with ×3 retry after CKMOD/CKDIV writes
  (`sd.c:1004-1037`); we poll bounded + retry once — compatible.
- Board phases are all-falling-edge, drive=2 on all lanes, zero pad
  delays (`gionee6795_lwt_l1/core/board.c:464-496`); `PAD_TUNE+0xEC`
  fields (DATWRDLY/DATRRDLY/CMDRDLY/CMDRRDLY/CLKTXDLY, 5 bits each) and
  per-lane `DAT_RDDLY0/1+0xF0/F4` are the tuning knobs if HS200+ is ever
  attempted. PERICFG engates for MSDC30_0..3 are bits 13..16 (left
  enabled by LK; we don't touch them, per Clocking above).
- eMMC boot-mode registers (`EMMC_CFG0` BOOTSTART etc.) exist only as
  defines in the kernel — the sequence is preloader-owned; nothing to
  copy. `MSDC_CFG` bit layout (CKSTB b7 RO, CKDIV b8-15, CKMOD b16-17
  W1C, HS400-src b18) cross-checked against `mt_sd.h:280-292`.

## Initialization sequence

`mmc_init()` follows the vendor probe order (`sd.c` `msdc_drv_probe`
+ `msdc_init_hw`), then the standard eMMC identification:

1. **Clock source/divider** — `mmc_topckgen_hclk()` (above), then
   `mmc_clock_set_div(hclk, 400 kHz)` after the register setup below
2. **MODE/PIO/START_BIT** — MSDC_CFG RMW: MODE=1, PIO=1, START_BIT=3
3. **Soft reset** — `mmc_hw_reset()`: MSDC_CFG.RST set + poll,
   FIFOCS.CLR set + poll, MSDC_INT write-back clear
4. **Card detect off** — MSDC_PS.CDEN cleared (eMMC is fixed media)
5. **Interrupts off** — MSDC_INTEN = 0, latched events cleared
6. **Pad/IOCON** — MSDC_PAD_TUNE = 0, MSDC_IOCON = DDLSEL
7. **Patch bits** — PATCH_BIT1 = `0xFFFF00C9`, PATCH_BIT0 bit30 set
8. **SDC_CFG** — DTOC=3 (bits31:24), SDIO (bit19) set, BUSWIDTH=0
9. **CMD0** GO_IDLE_STATE; **CMD8** SEND_IF_COND; **CMD1** SEND_OP_COND
   loop (HCS) until OCR busy bit; **CMD2** ALL_SEND_CID; **CMD3**
   SET_RELATIVE_ADDR (eMMC RCA is fixed at 1 — CMD3 takes no address
   argument on MMC and the response carries no RCA); **CMD9**
   SEND_CSD → capacity parse (CSD v2: C_SIZE bits[69:48],
   capacity = (C_SIZE+1) × 512 KiB); **CMD7** SELECT_CARD;
   raise bus clock to 25 MHz; **CMD16** SET_BLOCKLEN = 512

## Data transfers (PIO and descriptor DMA)

- `SDC_BLK_NUM` is programmed **before** the data command
  (CMD17/18/24/25); the BLKSZ field in SDC_CMD carries 512 per command.
- One PIO transfer covers the whole request (`count`×512 bytes), so
  `XFER_COMPL` applies per transfer as in the vendor PIO path.
- The descriptor path uses the vendor MSDC GPD/BD format: one 28-byte
  GPD followed by linked 16-byte BDs. Each BD covers at most 65,024
  bytes (127 whole sectors), and the list is bounded to 1,024
  descriptors. Descriptors are 64-byte aligned; data buffers must be
  64-byte aligned, sector sized, and wholly inside the identity-mapped
  low-DRAM window `0x40000000..0x5fffffff`. Unsupported or unsafe
  buffers use PIO.
- Before DMA, TX data and descriptors are cleaned to the point of
  coherency; RX buffers are cleaned/invalidated before device access and
  invalidated after completion. DMA mode disables PIO, enables data and
  descriptor error interrupts, and starts after command response. The
  IRQ handler records and clears observed W1C status; bounded polling is
  retained as a lost-interrupt fallback. Errors stop the engine and
  disable later DMA attempts, leaving PIO available.
- Reads drain `MSDC_RXDATA` while `MSDC_FIFOCS.RXCNT` allows, watching
  `MSDC_INT` DATCRCERR/DATTMO; writes fill `MSDC_TXDATA` while the
  128-byte FIFO has room (`TXCNT` < 128). Both are bounded by
  no-progress polling.
- Multi-block transfers end with an explicit CMD12 (no autocmd12);
  R1b commands (CMD7/CMD12) additionally wait, bounded, for DAT0 high
  (`MSDC_PS` bit16).
- `mmc_send_cmd` waits for `SDC_STS` SDCBUSY/CMDBUSY to clear before
  issuing, writes SDC_ARG then SDC_CMD, and polls `MSDC_INT`
  CMDRDY/RSPCRCERR/CMDTMO (write-back clearing the observed command
  bits only, so data-phase latches survive for the PIO loop).
- Reads and writes are bounded to the parsed card capacity (#30): when
  `g_mmc_capacity_blocks` is non-zero, a request whose `lba` or
  `lba+count` reaches past it fails with `-ERANGE` before any command
  is issued. An unparsed capacity (0) disables the check rather than
  blocking every transfer on a bad CSD.
- The negotiated transfer mode is recorded in `g_mmc_bus_width` (data
  lines) and `g_mmc_clock_hz` (bus clock) by `mmc_init`, so a log can
  distinguish the current 1-bit legacy SDR at 25 MHz from a future
  4/8-bit setup without re-deriving it from the init stages.

## Public API

| Function | Signature | Description |
|---|---|---|
| `mmc_init()` | `x0 = 0 ok, <0 error` | Full initialization, stores CID/CSD/capacity/RCA and the bus width/clock |
| `mmc_read_block(lba, buf, count)` | `x0 = blocks read, <0 error` | Descriptor DMA for eligible buffers, otherwise PIO; CMD17 / CMD18+CMD12, with retries; `-ERANGE` past capacity |
| `mmc_write_block(lba, buf, count)` | `x0 = blocks written, <0 error` | Descriptor DMA for eligible buffers, otherwise PIO; CMD24 / CMD25+CMD12, with retries; `-ERANGE` past capacity |
| `mmc_print_info()` | — | Dumps CID, CSD, capacity, bus width/clock, last error and retry count via UART |

`mmc_read_block_once` / `mmc_write_block_once` are the single-attempt
cores; the public functions wrap them with the retry policy below.

## Error codes and retries (#103)

Errors are Linux errno values (negated), classified at the source —
the wait helpers no longer return generic -1/-2, and the old ad-hoc
-3/-10/-11/-12 codes are gone:

| Code | Meaning | Retry? |
|---|---|---|
| `-EILSEQ` (-84) | command/data CRC error (MSDC_INT RSPCRCERR/DATCRCERR) | transient |
| `-ETIMEDOUT` (-110) | command/data timeout (CMDTMO/DATTMO), poll expiry, busy never cleared | transient |
| `-ENODEV` (-19) | driver not initialised | permanent |
| `-EINVAL` (-22) | `count == 0` | permanent |
| `-ERANGE` (-34) | `lba`/`lba+count` past the parsed card capacity (#30) | permanent |
| `-EIO` (-5) | card set R1 error bits 31..19 (except COM_CRC_ERROR bit 23) | permanent |

Transient errors are retried up to **3 attempts total**. Between
attempts `mmc_transfer_recover()` runs, then an exponential backoff
(`udelay`: 1 ms after attempt 1, 2 ms after attempt 2):

1. CMD12 STOP_TRANSMISSION if a multi-block transfer was streaming
2. bounded (100 ms) wait for SDCBUSY/CMDBUSY to clear
3. `mmc_hw_reset()` (soft reset + FIFO clear + event clear; the
   programmed divider/MODE survive, as in vendor `msdc_clk_stable`)
4. stale RX FIFO words drained (bounded at 256 words)

Every classified result is recorded in `g_mmc_last_error`
(0 on success) and every retry bumps `g_mmc_retry_count`;
`mmc_print_info()` (the shell `mmc` command) prints both.

## Internal helpers

- `mmc_reg_read(offset)`, `mmc_reg_write(offset, val)`
- `mmc_send_cmd(cmd, arg, resp_type, with_data, rw)` — `rw` uses the
  legacy caller convention (1=read, 0=write), mapped onto the hardware
  RW bit (1=write) inside the function
- `mmc_wait_cmd_done(timeout_ms)`, `mmc_wait_data_done(timeout_ms)`,
  `mmc_wait_cmd_idle(timeout_ms)` — poll MSDC_INT / SDC_STS
- `mmc_pio_read_block(buf, size)` / `mmc_pio_write_block(buf, size)` — FIFOCS-driven FIFO PIO
- `mmc_dma_prepare(buf, bytes, read)`, `mmc_dma_finish()`,
  `mmc_dma_cancel()` — bounded descriptor-DMA lifecycle
- `mmc_hw_reset()`, `mmc_clock_set_div(hclk, target)`, `mmc_topckgen_hclk()`
- `mmc_transfer_recover(count)`, `mmc_clear_status()`, `mmc_drain_rx()`
- `mmc_error_is_transient(rc)`, `mmc_retry_delay_us(attempt)` (pure helpers)

## Timeouts

- Command: 100 ms
- Data: 500 ms
- Init loop: 1 s total

All timeouts use `udelay()` (generic timer). Errors return negative codes instead of hanging. On MT6795 hardware `CNTPCT_EL0` is frozen at 0 under AINAOS (see `timer.md`), so `udelay` falls back to the PMU cycle counter (bounded-spin in both modes) — every wait above is iteration-bounded regardless.

## Testing

On QEMU: the driver is excluded from the default build (no MSDC at
0x11230000 in the virt machine; the GPT parser uses a RAM stub). The
retry/classification logic is exercised by a fault-injection image:

```
make mmcselfelf   # real driver + -DMMC_SELFTEST fake MMIO
bash tests/unit/test_mmc.sh
```

Under `MMC_SELFTEST` the fake MMIO mirrors the new-generation
semantics: MSDC_CFG reads back CKSTB set with RST self-cleared,
MSDC_PS reads DAT0/CMD idle high, MSDC_FIFOCS reports a full RX FIFO
and empty TX FIFO (both empty in timeout mode), SDC_STS always reads
not-busy, and an SDC_CMD write (opcode decoded from bits[5:0], no ACT
bit) latches the scripted MSDC_INT event bits. Data commands also
capture SDC_ARG/SDC_BLK_NUM into a 1 MiB RAM-backed fake card, and
`MSDC_TXDATA`/`MSDC_RXDATA` store/serve words against it, so a write
can be read back byte for byte. `mmc_fault_selftest()` asserts attempt
counts, retry counts and classified return codes for CRC-then-ok,
CRC-exhausted, timeout, R1-permanent, multi-block and write cases, plus
the #30 cases: an out-of-range write is refused with `-ERANGE` and
issues **no** command, and a 1 MiB (2048-block) CMD25 → CMD18
round-trip returns identical data with exactly those two data commands.

On hardware (MT6795): verified 2026-12-10/11. With the divider clamp
fixed (Clocking above), `mmc_init` completes on the BLU Pure XL:
boot-console diag shows stage 9, `rc=0`, hclk `0x0BEBC200`
(200 MHz), OCR `0xC0FF8000` (busy). GPT parses, the cache header
reads, and the stage-2 loader jumps to a CRC-valid blob
(`r=0x46200000`) or falls back on a corrupt one (`r=-1`, stage 6) —
see #105. A fallback boot then appends expdb seq 1+2
(`platform_init done` / `scheduler initialised`) with `corrupt=0`
when the expdb partition is dumped read-only via TWRP (`dd` p13 →
`tools/expdb_decode.py`) — the two-boot criterion above, met.

## Next steps

- #31: GPT parser (done)
- #32: stage 1/2 split with CRC (done)
- #34: AINA-FS on eMMC (in progress; unblocked on hardware by #108)
- #108: on-device reflash + expdb two-boot verification (done 2026-12-11, see Testing)
- #29: audit defects fixed upstream (#103/#108); no remaining code change
- #30: 1 MiB round-trip, capacity-bound refusal and recorded bus width/clock (QEMU; done)

## Device evidence - MMC hang bisect (#105, #137)

This section is an append-only record of the on-device bisect for the
`mmc_init` wedge. It supplements, and does not replace, the register-map
and retry documentation above.

- **Symptom:** after the #108 register-map rewrite, `mmc_init` wedged on
  hardware instead of returning a classified error. The failure was in the
  progress/timeout plumbing, not a card response: no forward progress was
  observed once the driver began waiting.
- **Divider bug (found and fixed):** the clock-divider ceiling calculation
  used a `csinc` sequence that produced the wrong `CKDIV` for some
  `hclk/target` combinations. The divider is now computed with the intended
  `ceil(hclk / (4 * target_hz))` result. This was a real code defect
  independent of the timer findings below.
- **Timer evidence (root cause of the wedge):** `CNTPCT_EL0` reads **0** on
  this device. In the instrumented run, `UDELTA=0` and `PCT=0`;
  `PCFG=0x3A0099` (the config read-back recorded by the same probe).
  With a zero
  physical counter, every `udelay()` completed immediately or never
  advanced as intended, so the bounded MMC waits could not make progress and
  `mmc_init` appeared to hang.
- **Working timebase:** the PMU cycle counter does tick. `PMCCNTR` was
  observed advancing with `PMD` approximately `0x1E85xx` across the sample
  window. The implemented fallback uses `PMCCNTR` when `CNTPCT_EL0` is
  unusable, gated behind the existing timer HAL.
- **APGPT path:** reads at `0x10008000` (the AP generic-timer block) never
  produced a counting value, and a `TVAL` write read back as `0x10` rather
  than the written value. That path is therefore not a usable fallback on
  this silicon either.
- **Status (updated at merge, 2026-12-11):** the PMCCNTR fallback and
  divider fix landed in `bd5fa2e` and are verified on device: `mmc_init`
  completes (stage 9, `rc=0`), the stage-2 loader jumps to a CRC-valid
  blob (`r=0x46200000`) or falls back on a corrupt header (`r=-1`,
  stage 6), and a fallback boot appends expdb seq 1+2 (`valid=2
  corrupt=0`) - the #108 two-boot criterion, met (see Testing above).
  QEMU coverage continues to come from `tests/unit/test_mmc.sh` and the
  timer tests.
