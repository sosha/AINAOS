// kernel/expdb.S — structured persistent log in the `expdb` partition (#108).
//
// The eMMC `expdb` partition (10 MiB on the BLU Pure XL, see
// device/blu-pure-xl/scatter.txt) holds a fixed-size ring of 4096
// fixed-size 512-byte records (2 MiB) at partition offset +8 MiB, as
// suggested in PLAN.md. Records are one MMC block each, so a torn write
// damages at most one record and the next boot's scan simply ignores it
// (bad magic or bad CRC).
//
// Record format (512 bytes, little-endian, offsets in hex):
//   0x00 u32 magic        "AXL1" (0x314C5841)
//   0x04 u32 seq          monotonic, resumes after reboot (scan finds max)
//   0x08 u64 timestamp_ns timer_uptime_ns() at log time (0 before timer_init)
//   0x10 u32 level        0=PANIC 1=ERROR 2=WARN 3=INFO 4=DEBUG
//   0x14 u16 msg_len      bytes used of the message field (<=448)
//   0x16 u16 comp_len     bytes used of the component field (<=32)
//   0x18 u32 crc32        CRC-32/ISO-HDLC over all 512 bytes with this
//                         field zeroed (sealed last, by the writer)
//   0x1C u32 version      1
//   0x20 char comp[32]    component tag, NUL padded, truncated to 32
//   0x40 char msg[448]    message bytes, truncated to 448
//
// Persistence: expdb_init() locates `expdb` via GPT (mmc_init +
// gpt_init + gpt_partition_range), checks the partition is at least
// 8 MiB + 2 MiB, then scans the ring once, validating magic/version/
// lengths/CRC per record and remembering max(seq). The next record is
// written at (slot_of_max_seq + 1) mod 4096 with seq = max_seq + 1, so
// the log continues where the previous boot stopped. There is no
// in-RAM buffering: every expdb_log() is one synchronous MMC block
// write before it returns, which is what makes the panic-path record
// meaningful. The cost is one block write per log call and one
// Chunked multi-block scan per expdb_init (128 records per MMC
// transaction), keeping boot latency low (~0.1-0.3s vs ~4s single-block).
//
// Before a successful expdb_init, expdb_log*() is a cheap no-op that
// bumps g_expdb_dropped and returns -ENODEV; in particular the panic
// path never initialises storage implicitly. A reentrancy guard
// (g_expdb_in_log) makes a fault inside the MMC write itself return
// -EBUSY instead of recursing.
//
// Host side: tools/expdb_decode.py parses a raw dump of the partition
// (or of the ring region) and emits text/JSON; see
// docs/hardware/expdb.md for the full format and dump instructions.

.equ EXPDB_MAGIC_LO, 0x5841          // "AX" (low half of "AXL1")
.equ EXPDB_MAGIC_HI, 0x314C          // "L1" (high half)
.equ EXPDB_VERSION,  1
.equ EXPDB_REC_SIZE, 512
.equ EXPDB_RING_RECORDS, 4096
.equ EXPDB_RING_OFFSET_BLOCKS, 16384   // 8 MiB into the partition
.equ EXPDB_RING_BLOCKS, 4096           // 2 MiB ring
.equ EXPDB_REQUIRED_BLOCKS, 20480      // offset + ring (10 MiB partition)
.equ EXPDB_COMP_MAX, 32
.equ EXPDB_MSG_MAX, 448
.equ EXPDB_OFF_MAGIC, 0x00
.equ EXPDB_OFF_SEQ,   0x04
.equ EXPDB_OFF_TS,    0x08
.equ EXPDB_OFF_LEVEL, 0x10
.equ EXPDB_OFF_MSGLEN,0x14
.equ EXPDB_OFF_COMPLEN,0x16
.equ EXPDB_OFF_CRC,   0x18
.equ EXPDB_OFF_VER,   0x1C
.equ EXPDB_OFF_COMP,  0x20
.equ EXPDB_OFF_MSG,   0x40

// Log levels (syslog-flavoured; lower is more severe).
.equ EXPDB_LVL_PANIC, 0
.equ EXPDB_LVL_ERROR, 1
.equ EXPDB_LVL_WARN,  2
.equ EXPDB_LVL_INFO,  3
.equ EXPDB_LVL_DEBUG, 4

.equ ENODEV, -19
.equ EIO,    -5
.equ EBUSY,  -16
.equ EINVAL, -22
.equ ENOSPC, -28

.section .bss
.align 8
.global g_expdb_valid
g_expdb_valid:
    .zero 8                          // 1 after a successful expdb_init

.global g_expdb_base_lba
g_expdb_base_lba:
    .zero 8                          // absolute LBA of ring slot 0

.global g_expdb_part_first
g_expdb_part_first:
    .zero 8

.global g_expdb_part_last
g_expdb_part_last:
    .zero 8

.global g_expdb_next_seq
g_expdb_next_seq:
    .zero 8                          // seq of the next record to write

.global g_expdb_next_slot
g_expdb_next_slot:
    .zero 8                          // ring slot of the next record

.global g_expdb_written
g_expdb_written:
    .zero 8                          // successful writes since expdb_init

.global g_expdb_write_errors
g_expdb_write_errors:
    .zero 8                          // failed writes since expdb_init

.global g_expdb_dropped
g_expdb_dropped:
    .zero 8                          // calls dropped (not init / reentrant)

.global g_expdb_valid_records
g_expdb_valid_records:
    .zero 8                          // valid records found by the last scan

.global g_expdb_scan_errors
g_expdb_scan_errors:
    .zero 8                          // unreadable blocks in the last scan

.global g_expdb_in_log
g_expdb_in_log:
    .zero 8                          // reentrancy guard (panic-path safety)

.align 8
g_expdb_rec_buf:
    .zero EXPDB_REC_SIZE             // one record being built/scanned
g_expdb_scan_buf:
    .skip 128 * EXPDB_REC_SIZE       // chunked-scan staging (128 records)

.section .text
.align 4

// ------------------------------------------------------------
// expdb_record_valid(buf) -> x0 (1 = valid, 0 = not)
//   Checks magic, version and field lengths, then CRC-32 over the
//   whole record with the CRC field zeroed (restored before return).
//   Preserves x19-x28.
// ------------------------------------------------------------
.global expdb_record_valid
.type expdb_record_valid, @function
expdb_record_valid:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0                      // buf
    ldr w9, [x19, #EXPDB_OFF_MAGIC]
    movz w10, #EXPDB_MAGIC_LO
    movk w10, #EXPDB_MAGIC_HI, lsl #16
    cmp w9, w10
    b.ne expdb_rv_no

    ldr w9, [x19, #EXPDB_OFF_VER]
    cmp w9, #EXPDB_VERSION
    b.ne expdb_rv_no

    ldrh w9, [x19, #EXPDB_OFF_MSGLEN]
    cmp w9, #EXPDB_MSG_MAX
    b.hi expdb_rv_no

    ldrh w9, [x19, #EXPDB_OFF_COMPLEN]
    cmp w9, #EXPDB_COMP_MAX
    b.hi expdb_rv_no

    ldr w20, [x19, #EXPDB_OFF_CRC]   // stored CRC
    str wzr, [x19, #EXPDB_OFF_CRC]   // zero for the calculation
    mov x0, #-1                      // CRC-32/ISO-HDLC initial value
    mov x1, x19
    mov x2, #EXPDB_REC_SIZE
    bl gpt_crc32
    mvn w0, w0
    str w20, [x19, #EXPDB_OFF_CRC]   // restore
    cmp w0, w20
    b.ne expdb_rv_no

    mov x0, #1
    b expdb_rv_done
expdb_rv_no:
    mov x0, #0
expdb_rv_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size expdb_record_valid, . - expdb_record_valid

// ------------------------------------------------------------
// expdb_scan() -> void (internal)
//   Walks all 4096 ring slots, validating each record, and sets
//   g_expdb_next_seq / g_expdb_next_slot / g_expdb_valid_records /
//   g_expdb_scan_errors. Assumes g_expdb_base_lba is set. Empty,
//   erased (0xFF...), corrupt and unreadable slots are skipped;
//   only CRC-valid records contribute their sequence number, so a
//   torn/garbage record can never poison the resume point.
// ------------------------------------------------------------
.type expdb_scan, @function
expdb_scan:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #16                  // temp: blocks read this chunk ([sp])

    adrp x26, g_expdb_base_lba
    add x26, x26, :lo12:g_expdb_base_lba
    ldr x26, [x26]                   // ring base LBA
    adrp x25, g_expdb_rec_buf
    add x25, x25, :lo12:g_expdb_rec_buf

    mov x19, #0                      // slot
    mov x20, #0                      // max seq seen
    mov x21, #0                      // slot of max seq
    mov x22, #0                      // valid record count
    mov x23, #0                      // scan (read) errors
    mov x24, #0                      // found-any flag

    // Chunked scan: one multi-block MMC read per 128 records instead
    // of 4096 single-block transactions (boot latency, #56 follow-up).
    adrp x27, g_expdb_scan_buf
    add x27, x27, :lo12:g_expdb_scan_buf
expdb_scan_loop:
    cmp x19, #EXPDB_RING_RECORDS
    b.hs expdb_scan_done
    mov x10, #EXPDB_RING_RECORDS
    sub x10, x10, x19                // remaining slots
    mov x11, #128
    cmp x10, x11
    b.lo 1f
    mov x10, x11
1:
    mov x28, x10                     // requested chunk blocks
    add x0, x26, x19                 // lba = base + slot
    mov x1, x27
    mov x2, x10
    bl mmc_read_block
    cmp x0, #1
    b.lt expdb_scan_chunkerr         // <=0: whole chunk unreadable
    cmp x0, x28
    b.le 2f
    mov x0, x28                      // clamp to requested
2:
    str x0, [sp]                     // blocks actually read (temp)
    mov x12, x27                     // record cursor
    mov x11, #0                      // index in chunk
es_rec_loop:
    ldr x13, [sp]
    cmp x11, x13
    b.hs es_chunk_done
    mov x0, x12
    bl expdb_record_valid
    cbz x0, es_rec_next              // empty/corrupt: skip
    add x22, x22, #1
    ldr w9, [x12, #EXPDB_OFF_SEQ]    // zero-extended seq
    cbnz x24, 3f
    b es_take
3:
    cmp x9, x20
    b.ls es_rec_next                 // not newer than max: keep old
es_take:
    mov x20, x9                      // max seq
    add x21, x19, x11                // its slot = chunk base + i
    mov x24, #1
es_rec_next:
    add x11, x11, #1
    add x12, x12, #EXPDB_REC_SIZE
    b es_rec_loop
es_chunk_done:
    ldr x9, [sp]
    cmp x9, x28
    b.hs es_advance
    sub x13, x28, x9
    add x23, x23, x13                // short read: missing blocks = errors
es_advance:
    add x19, x19, x28
    b expdb_scan_loop
expdb_scan_chunkerr:
    add x23, x23, x28
    add x19, x19, x28
    b expdb_scan_loop

expdb_scan_done:
    adrp x9, g_expdb_valid_records
    add x9, x9, :lo12:g_expdb_valid_records
    str x22, [x9]

    adrp x9, g_expdb_scan_errors
    add x9, x9, :lo12:g_expdb_scan_errors
    str x23, [x9]

    adrp x9, g_expdb_next_seq
    add x9, x9, :lo12:g_expdb_next_seq
    cbz x24, expdb_scan_fresh
    add x10, x20, #1                 // max_seq + 1
    b 2f
expdb_scan_fresh:
    mov x10, #1                      // first ever record: seq 1
2:
    str x10, [x9]

    adrp x9, g_expdb_next_slot
    add x9, x9, :lo12:g_expdb_next_slot
    cbz x24, expdb_scan_fresh_slot
    add x10, x21, #1
    cmp x10, #EXPDB_RING_RECORDS
    b.lo 3f
    mov x10, #0                      // wrapped past the last slot
    b 3f
expdb_scan_fresh_slot:
    mov x10, #0
3:
    str x10, [x9]

    add sp, sp, #16                  // drop chunk temp
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size expdb_scan, . - expdb_scan

// ------------------------------------------------------------
// expdb_init() -> x0 (0=ok, <0=error)
//   mmc_init + gpt_init + locate `expdb` + size check + ring scan.
//   Sets g_expdb_valid=1 only on full success (and clears it on
//   entry, so a failed re-init disables logging rather than writing
//   to a stale ring location). Re-running it re-scans the ring, which
//   is how a later boot (or the shell `expdb` command after a second
//   base was selected on QEMU) resumes the sequence. Resets the
//   per-session written/write-error counters.
// ------------------------------------------------------------
.global expdb_init
.type expdb_init, @function
expdb_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    adrp x9, g_expdb_valid
    add x9, x9, :lo12:g_expdb_valid
    str xzr, [x9]

    adrp x9, g_expdb_written
    add x9, x9, :lo12:g_expdb_written
    str xzr, [x9]
    adrp x9, g_expdb_write_errors
    add x9, x9, :lo12:g_expdb_write_errors
    str xzr, [x9]

    bl mmc_init
    cmp x0, #0
    b.lt expdb_init_fail
    bl gpt_init
    cmp x0, #0
    b.lt expdb_init_fail

    adr x0, expdb_part_name          // "expdb"
    mov x1, #5
    bl gpt_partition_range
    cmp x0, #0
    b.lt expdb_init_fail          // ENOENT/EINVAL from the GPT layer
    mov x19, x0                      // first_lba
    mov x20, x1                      // last_lba

    sub x21, x20, x19                // size-1
    add x21, x21, #1                 // size in blocks
    mov x22, #EXPDB_REQUIRED_BLOCKS
    cmp x21, x22
    b.lo expdb_init_nospc            // partition smaller than the ring

    adrp x9, g_expdb_part_first
    add x9, x9, :lo12:g_expdb_part_first
    str x19, [x9]
    adrp x9, g_expdb_part_last
    add x9, x9, :lo12:g_expdb_part_last
    str x20, [x9]

    mov x22, #EXPDB_RING_OFFSET_BLOCKS
    add x22, x19, x22                // ring base = first + 8 MiB
    adrp x9, g_expdb_base_lba
    add x9, x9, :lo12:g_expdb_base_lba
    str x22, [x9]

    bl expdb_scan

    adrp x9, g_expdb_valid
    add x9, x9, :lo12:g_expdb_valid
    mov x10, #1
    str x10, [x9]

    mov x0, #0
    b expdb_init_done

expdb_init_nospc:
    mov x0, #ENOSPC
expdb_init_fail:
    // x0 already holds the negative error from the failing call
    // (or ENOSPC just loaded above); fall through with it.
expdb_init_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size expdb_init, . - expdb_init

// ------------------------------------------------------------
// expdb_log(level, component, msg, msg_len) -> x0 (0=ok, <0=error)
//   x0 level (EXPDB_LVL_*), x1 component (NUL-terminated ASCII or 0,
//   copied up to 32 bytes), x2 message bytes, x3 message length
//   (copied up to 448 bytes; NULL message logs an empty string).
//   Builds one record, seals it with CRC-32, and writes it
//   synchronously to the next ring slot. Sequence/slot advance only
//   on a successful write. Returns -ENODEV (and bumps
//   g_expdb_dropped) when expdb_init has not succeeded, -EBUSY on
//   reentrant entry (e.g. a fault inside the MMC write on the panic
//   path), or the MMC driver's negative error / -EIO on write
//   failure (and bumps g_expdb_write_errors).
// ------------------------------------------------------------
.global expdb_log
.type expdb_log, @function
expdb_log:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                      // level
    mov x20, x1                      // component ptr
    mov x21, x2                      // message ptr
    mov x22, x3                      // message length
    adrp x23, g_expdb_rec_buf
    add x23, x23, :lo12:g_expdb_rec_buf
    mov x24, #0                      // result (set on every exit path)

    adrp x9, g_expdb_valid
    add x9, x9, :lo12:g_expdb_valid
    ldr x10, [x9]
    cbnz x10, expdb_log_check_guard
    adrp x9, g_expdb_dropped
    add x9, x9, :lo12:g_expdb_dropped
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    mov x24, #ENODEV
    b expdb_log_ret

expdb_log_check_guard:
    adrp x9, g_expdb_in_log
    add x9, x9, :lo12:g_expdb_in_log
    ldr x10, [x9]
    cbnz x10, expdb_log_busy
    mov x10, #1
    str x10, [x9]
    b expdb_log_build

expdb_log_busy:
    adrp x9, g_expdb_dropped
    add x9, x9, :lo12:g_expdb_dropped
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    mov x24, #EBUSY
    b expdb_log_ret

expdb_log_build:
    // Zero the whole record first (padding and the CRC field start
    // at zero; the CRC is computed over exactly this image and
    // stored last).
    mov x10, #0
1:
    str xzr, [x23, x10]
    add x10, x10, #8
    cmp x10, #EXPDB_REC_SIZE
    b.ne 1b

    movz w9, #EXPDB_MAGIC_LO
    movk w9, #EXPDB_MAGIC_HI, lsl #16
    str w9, [x23, #EXPDB_OFF_MAGIC]

    adrp x9, g_expdb_next_seq
    add x9, x9, :lo12:g_expdb_next_seq
    ldr x10, [x9]
    str w10, [x23, #EXPDB_OFF_SEQ]   // seq truncated to u32

    bl timer_uptime_ns               // 0 if the timer is not up yet
    str x0, [x23, #EXPDB_OFF_TS]

    str w19, [x23, #EXPDB_OFF_LEVEL]

    mov w9, #EXPDB_VERSION
    str w9, [x23, #EXPDB_OFF_VER]

    // Component length: strlen capped at EXPDB_COMP_MAX (x24).
    mov x24, #0
    cbz x20, expdb_log_comp_len_done
2:
    cmp x24, #EXPDB_COMP_MAX
    b.hs expdb_log_comp_len_done
    ldrb w10, [x20, x24]
    cbz w10, expdb_log_comp_len_done
    add x24, x24, #1
    b 2b
expdb_log_comp_len_done:
    strh w24, [x23, #EXPDB_OFF_COMPLEN]
    // Copy component bytes to buf+EXPDB_OFF_COMP.
    cbz x20, expdb_log_comp_done
    mov x9, #0
3:
    cmp x9, x24
    b.hs expdb_log_comp_done
    ldrb w10, [x20, x9]
    add x11, x23, #EXPDB_OFF_COMP
    strb w10, [x11, x9]
    add x9, x9, #1
    b 3b
expdb_log_comp_done:

    // Message length: caller length capped at EXPDB_MSG_MAX (x25).
    mov x25, #0
    cbz x21, expdb_log_msg_len_done
    mov x25, x22
    cmp x25, #EXPDB_MSG_MAX
    b.ls expdb_log_msg_len_done
    mov x25, #EXPDB_MSG_MAX
expdb_log_msg_len_done:
    strh w25, [x23, #EXPDB_OFF_MSGLEN]
    cbz x21, expdb_log_msg_done
    mov x9, #0
4:
    cmp x9, x25
    b.hs expdb_log_msg_done
    ldrb w10, [x21, x9]
    add x11, x23, #EXPDB_OFF_MSG
    strb w10, [x11, x9]
    add x9, x9, #1
    b 4b
expdb_log_msg_done:

    // Seal: CRC field is still zero. gpt_crc32 returns the
    // un-inverted CRC; store its complement (zlib convention).
    mov x0, #-1
    mov x1, x23
    mov x2, #EXPDB_REC_SIZE
    bl gpt_crc32
    mvn w0, w0
    str w0, [x23, #EXPDB_OFF_CRC]

    adrp x9, g_expdb_base_lba
    add x9, x9, :lo12:g_expdb_base_lba
    ldr x9, [x9]                     // ring base
    adrp x10, g_expdb_next_slot
    add x10, x10, :lo12:g_expdb_next_slot
    ldr x10, [x10]                   // next slot
    add x0, x9, x10                  // lba = base + slot
    mov x1, x23
    mov x2, #1
    bl mmc_write_block
    cmp x0, #1
    b.eq expdb_log_written

    // Write failed: keep the MMC error if it gave one, else -EIO
    // (e.g. the QEMU stub reporting 0 blocks with no image base).
    mov x24, x0
    cmp x0, #0
    b.lt 5f
    mov x24, #EIO
5:
    adrp x9, g_expdb_write_errors
    add x9, x9, :lo12:g_expdb_write_errors
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    b expdb_log_finish

expdb_log_written:
    mov x24, #0
    adrp x9, g_expdb_written
    add x9, x9, :lo12:g_expdb_written
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]

    adrp x9, g_expdb_next_seq
    add x9, x9, :lo12:g_expdb_next_seq
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]

    adrp x9, g_expdb_next_slot
    add x9, x9, :lo12:g_expdb_next_slot
    ldr x10, [x9]
    add x10, x10, #1
    cmp x10, #EXPDB_RING_RECORDS
    b.lo 6f
    mov x10, #0
6:
    str x10, [x9]

expdb_log_finish:
    adrp x9, g_expdb_in_log
    add x9, x9, :lo12:g_expdb_in_log
    str xzr, [x9]

expdb_log_ret:
    mov x0, x24
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size expdb_log, . - expdb_log

// ------------------------------------------------------------
// expdb_log_str(level, component, msg_cstr) -> x0 (0=ok, <0=error)
//   Convenience wrapper for NUL-terminated messages (boot stages,
//   panic, shell events). The length scan stops at EXPDB_MSG_MAX
//   because expdb_log truncates there anyway.
// ------------------------------------------------------------
.global expdb_log_str
.type expdb_log_str, @function
expdb_log_str:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0                      // level
    mov x20, x1                      // component
    mov x21, x2                      // message (NUL-terminated)

    mov x22, #0                      // strlen capped at EXPDB_MSG_MAX
    cbz x21, expdb_ls_have_len
1:
    cmp x22, #EXPDB_MSG_MAX
    b.hs expdb_ls_have_len
    ldrb w9, [x21, x22]
    cbz w9, expdb_ls_have_len
    add x22, x22, #1
    b 1b
expdb_ls_have_len:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl expdb_log
    mov x22, x0                      // result (x0 is clobbered below)

    mov x0, x22
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size expdb_log_str, . - expdb_log_str

// ------------------------------------------------------------
// expdb_print_info() -> void
//   One UART status line (shell `expdb` command):
//   expdb: valid=<d> base=<d> seq=<d> slot=<d> records=<d>
//          written=<d> werr=<d> dropped=<d>\r\n
// ------------------------------------------------------------
.global expdb_print_info
.type expdb_print_info, @function
expdb_print_info:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adr x0, msg_expdb_pre
    bl uart_puts
    adrp x0, g_expdb_valid
    add x0, x0, :lo12:g_expdb_valid
    ldr x0, [x0]
    bl uart_putdec

    adr x0, msg_expdb_base
    bl uart_puts
    adrp x0, g_expdb_base_lba
    add x0, x0, :lo12:g_expdb_base_lba
    ldr x0, [x0]
    bl uart_putdec

    adr x0, msg_expdb_seq
    bl uart_puts
    adrp x0, g_expdb_next_seq
    add x0, x0, :lo12:g_expdb_next_seq
    ldr x0, [x0]
    bl uart_putdec

    adr x0, msg_expdb_slot
    bl uart_puts
    adrp x0, g_expdb_next_slot
    add x0, x0, :lo12:g_expdb_next_slot
    ldr x0, [x0]
    bl uart_putdec

    adr x0, msg_expdb_records
    bl uart_puts
    adrp x0, g_expdb_valid_records
    add x0, x0, :lo12:g_expdb_valid_records
    ldr x0, [x0]
    bl uart_putdec

    adr x0, msg_expdb_written
    bl uart_puts
    adrp x0, g_expdb_written
    add x0, x0, :lo12:g_expdb_written
    ldr x0, [x0]
    bl uart_putdec

    adr x0, msg_expdb_werr
    bl uart_puts
    adrp x0, g_expdb_write_errors
    add x0, x0, :lo12:g_expdb_write_errors
    ldr x0, [x0]
    bl uart_putdec

    adr x0, msg_expdb_dropped
    bl uart_puts
    adrp x0, g_expdb_dropped
    add x0, x0, :lo12:g_expdb_dropped
    ldr x0, [x0]
    bl uart_putdec

    adr x0, msg_expdb_crlf
    bl uart_puts

    ldp x29, x30, [sp], #16
    ret
.size expdb_print_info, . - expdb_print_info

// ------------------------------------------------------------
// expdb_dump_hex() -> x0 (records dumped)
//   Re-reads the ring and prints every CRC-valid record as one
//   UART line:  EXPDBREC slot=<d> seq=<d> hex=<1024 hex chars>\r\n
//   This is the bring-up/debug path for machines with no block
//   device access to the host (e.g. QEMU): capture the serial log,
//   extract the hex payloads, and feed them to
//   tools/expdb_decode.py. Records are emitted in slot order (not
//   sequence order); the decoder sorts by seq. No-op (returns 0)
//   unless expdb_init succeeded.
// ------------------------------------------------------------
.global expdb_dump_hex
.type expdb_dump_hex, @function
expdb_dump_hex:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    adrp x9, g_expdb_valid
    add x9, x9, :lo12:g_expdb_valid
    ldr x10, [x9]
    cbz x10, expdb_dump_none

    adrp x22, g_expdb_base_lba
    add x22, x22, :lo12:g_expdb_base_lba
    ldr x22, [x22]                   // ring base
    adrp x20, g_expdb_rec_buf
    add x20, x20, :lo12:g_expdb_rec_buf

    mov x19, #0                      // slot
    mov x21, #0                      // dumped count
expdb_dump_loop:
    cmp x19, #EXPDB_RING_RECORDS
    b.hs expdb_dump_done
    add x0, x22, x19
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    cmp x0, #1
    b.ne expdb_dump_next

    mov x0, x20
    bl expdb_record_valid
    cbz x0, expdb_dump_next

    adr x0, msg_expdbrec_pre
    bl uart_puts
    mov x0, x19
    bl uart_putdec
    adr x0, msg_expdbrec_seq
    bl uart_puts
    ldr w0, [x20, #EXPDB_OFF_SEQ]
    bl uart_putdec
    adr x0, msg_expdbrec_hex
    bl uart_puts

    mov x23, #0                      // byte index
expdb_dump_byte:
    cmp x23, #EXPDB_REC_SIZE
    b.hs expdb_dump_byte_done
    ldrb w24, [x20, x23]             // byte (callee-saved: survives uart_putc)
    lsr w9, w24, #4                  // high nibble
    add w9, w9, #48                  // '0'
    cmp w9, #58                      // ':' -> letters follow '9'
    b.lt 1f
    add w9, w9, #7                   // 'A'..'F' band
1:
    mov w1, w9
    bl uart_putc
    and w9, w24, #15                 // low nibble
    add w9, w9, #48
    cmp w9, #58
    b.lt 2f
    add w9, w9, #7
2:
    mov w1, w9
    bl uart_putc
    add x23, x23, #1
    b expdb_dump_byte
expdb_dump_byte_done:
    adr x0, msg_expdb_crlf
    bl uart_puts
    add x21, x21, #1

expdb_dump_next:
    add x19, x19, #1
    b expdb_dump_loop

expdb_dump_done:
    mov x0, x21
    b expdb_dump_ret
expdb_dump_none:
    mov x0, #0
expdb_dump_ret:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size expdb_dump_hex, . - expdb_dump_hex

.section .rodata
expdb_part_name:
    .asciz "expdb"
msg_expdb_pre:     .asciz "expdb: valid="
msg_expdb_base:    .asciz " base="
msg_expdb_seq:     .asciz " seq="
msg_expdb_slot:    .asciz " slot="
msg_expdb_records: .asciz " records="
msg_expdb_written: .asciz " written="
msg_expdb_werr:    .asciz " werr="
msg_expdb_dropped: .asciz " dropped="
msg_expdb_crlf:    .asciz "\r\n"
msg_expdbrec_pre:  .asciz "EXPDBREC slot="
msg_expdbrec_seq:  .asciz " seq="
msg_expdbrec_hex:  .asciz " hex="
