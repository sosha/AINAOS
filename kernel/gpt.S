// kernel/gpt.S — GUID Partition Table (GPT) parser for AINAOS.
// 
// GPT layout (per UEFI spec 2.10+):
//   LBA0         Protective MBR
//   LBA1         GPT Header (Primary)
//   LBA2..LBA33  Partition Entry Array (128 entries × 128 bytes = 16 KiB = 4 blocks)
//   ...          Data partitions
//   Last LBA-33  Partition Entry Array (Backup)
//   Last LBA-1   GPT Header (Backup)
//   Last LBA     Protective MBR (Backup)
//
// Protective MBR (LBA0, 512 bytes):
//   0x000   u8    boot_indicator     (0x00)
//   0x001   u8    start_chs[3]       (0x00, 0x02, 0x00)
//   0x004   u8    partition_type     (0xEE = GPT protective)
//   0x005   u8    end_chs[3]         (0xFF, 0xFF, 0xFF)
//   0x008   u32   start_lba          (1)
//   0x00C   u32   size_in_sectors    (0xFFFFFFFF or actual-1)
//   0x1FE   u16   signature          (0xAA55)
//
// GPT Header (LBA1, 512 bytes min, 92 bytes used):
//   0x000   u64   signature          "EFI PART" (0x5452415020494645)
//   0x008   u32   revision           0x00010000 (1.0)
//   0x00C   u32   header_size        92 (0x5C)
//   0x010   u32   header_crc32       CRC32 of header with this field zeroed
//   0x014   u32   reserved           0
//   0x018   u64   current_lba        LBA of this header (1)
//   0x020   u64   backup_lba         LBA of backup header (last_lba)
//   0x028   u64   first_usable_lba   First LBA for partitions
//   0x030   u64   last_usable_lba    Last LBA for partitions
//   0x038   u16   disk_guid[8]       Disk GUID (16 bytes)
//   0x048   u64   part_entry_lba     LBA of partition entry array (2)
//   0x050   u32   part_entry_count   Number of entries (128)
//   0x054   u32   part_entry_size    Size of each entry (128)
//   0x058   u32   part_array_crc32   CRC32 of partition entry array
//   0x05C   ...  reserved to 512
//
// Partition Entry (128 bytes each, 128 entries = 16 KiB):
//   0x00    u16   type_guid[8]       Partition type GUID (16 bytes)
//   0x10    u16   unique_guid[8]     Unique partition GUID (16 bytes)
//   0x20    u64   first_lba          Starting LBA
//   0x28    u64   last_lba           Ending LBA (inclusive)
//   0x30    u64   attributes         Attribute flags
//   0x38    u16   name[36]           Partition name (UTF-16LE, 72 bytes)
//
// Known partition type GUIDs (MediaTek/MTK common):
//   preloader:    2E54B353-1271-4842-806F-E436D6AF6985 (custom)
//   pgpt:         0FC63DAF-8483-4772-8E79-3D69D8477DE4 (EFI System?)
//   ... others are often custom or Linux filesystem GUIDs

.equ GPT_BLOCK_SIZE, 512
.equ GPT_HEADER_LBA, 1
.equ GPT_PART_ARRAY_LBA, 2
.equ GPT_PART_COUNT, 128
.equ GPT_PART_ENTRY_SIZE, 128
.equ GPT_PART_ARRAY_BLOCKS, 4          // 128 * 128 / 512 = 4
.equ GPT_MBR_SIGNATURE, 0xAA55
.equ GPT_HEADER_SIGNATURE_LO, 0x54524150  // "PART"
.equ GPT_HEADER_SIGNATURE_HI, 0x20494645  // "EFI "
.equ GPT_MBR_PROTECTIVE_TYPE, 0xEE

// CRC32 polynomial (ISO-HDLC, same as zlib)
.equ CRC32_POLY_LO, 0x8320
.equ CRC32_POLY_HI, 0xEDB8

// Error codes (match kernel/syscall.S and fs/ainafs/ainafs.S)
.equ ENOENT, -2
.equ EIO,    -5
.equ EINVAL, -22
.equ ENOSPC, -28

// GPT Header offsets
.equ HDR_SIG_LO,        0x00
.equ HDR_SIG_HI,        0x04
.equ HDR_REVISION,      0x08
.equ HDR_SIZE,          0x0C
.equ HDR_CRC32,         0x10
.equ HDR_CURRENT_LBA,   0x18
.equ HDR_BACKUP_LBA,    0x20
.equ HDR_FIRST_USABLE,  0x28
.equ HDR_LAST_USABLE,   0x30
.equ HDR_DISK_GUID,     0x38
.equ HDR_PART_ENTRY_LBA,0x48
.equ HDR_PART_COUNT,    0x50
.equ HDR_PART_ENTRY_SZ, 0x54
.equ HDR_PART_ARRAY_CRC,0x58

// Partition Entry offsets
.equ ENT_TYPE_GUID,     0x00
.equ ENT_UNIQUE_GUID,   0x10
.equ ENT_FIRST_LBA,     0x20
.equ ENT_LAST_LBA,      0x28
.equ ENT_ATTRIBUTES,    0x30
.equ ENT_NAME,          0x38

// MBR offsets
.equ MBR_PART_TYPE,     0x04
.equ MBR_START_LBA,     0x08
.equ MBR_SIZE_SECTORS,  0x0C
.equ MBR_SIG,           0x1FE

.section .bss
.align 8
.global g_gpt_valid
g_gpt_valid:
    .zero 8

.global g_gpt_part_count
g_gpt_part_count:
    .zero 4

.global g_gpt_first_usable
g_gpt_first_usable:
    .zero 8

.global g_gpt_last_usable
g_gpt_last_usable:
    .zero 8

.global g_gpt_part_entry_lba
g_gpt_part_entry_lba:
    .zero 8

.section .text
.align 4

// ------------------------------------------------------------
// gpt_init() -> x0 (0=ok, <0=error)
//   Reads and validates protective MBR, primary GPT header,
//   and partition entry array. Caches key fields.
// ------------------------------------------------------------
.global gpt_init
.type gpt_init, @function
gpt_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    // Allocate temp buffers on stack
    sub sp, sp, #GPT_BLOCK_SIZE        // MBR buffer
    mov x19, sp
    sub sp, sp, #GPT_BLOCK_SIZE        // GPT header buffer
    mov x20, sp
    sub sp, sp, #GPT_PART_ARRAY_BLOCKS * GPT_BLOCK_SIZE  // partition array buffer
    mov x21, sp

    // ---- Read Protective MBR (LBA 0) ----
    mov x0, #0
    mov x1, x19
    mov x2, #1
    bl mmc_read_block
    cmp x0, #1
    b.ne gpt_fail_mbr_read

    // Validate MBR signature (0x1FE = 0xAA55)
    ldrh w22, [x19, #MBR_SIG]
    mov w23, #GPT_MBR_SIGNATURE
    cmp w22, w23
    b.ne gpt_fail_mbr_sig

    // Validate partition type is protective (0xEE)
    ldrb w22, [x19, #MBR_PART_TYPE]
    mov w23, #GPT_MBR_PROTECTIVE_TYPE
    cmp w22, w23
    b.ne gpt_fail_mbr_type

    // ---- Read GPT Header (LBA 1) ----
    mov x0, #GPT_HEADER_LBA
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    cmp x0, #1
    b.ne gpt_fail_hdr_read

    // Validate signature "EFI PART" (little-endian: 0x54524150 0x20494645)
    ldr w22, [x20, #HDR_SIG_LO]
    ldr w23, [x20, #HDR_SIG_HI]
    movz w24, #0x4150
    movk w24, #0x5452, lsl #16
    movz w25, #0x4645
    movk w25, #0x2049, lsl #16
    cmp w22, w24
    b.ne gpt_fail_hdr_sig
    cmp w23, w25
    b.ne gpt_fail_hdr_sig

    // Validate revision (>= 1.0)
    ldr w22, [x20, #HDR_REVISION]
    cmp w22, #0x00010000
    b.lo gpt_fail_hdr_rev

    // Validate header size (>= 92)
    ldr w22, [x20, #HDR_SIZE]
    cmp w22, #92
    b.lo gpt_fail_hdr_size

    // Validate header CRC32 (field at 0x10 must be zeroed for calculation)
    // Save original CRC32, zero it, compute, compare
    ldr w22, [x20, #HDR_CRC32]
    str wzr, [x20, #HDR_CRC32]
    mov x0, #0xFFFFFFFF
    mov x1, x20
    mov x2, #92
    bl gpt_crc32
    mvn w0, w0
    str w22, [x20, #HDR_CRC32]        // restore
    cmp w0, w22
    b.ne gpt_fail_hdr_crc

    // Validate current LBA == 1
    ldr x22, [x20, #HDR_CURRENT_LBA]
    movz x23, #GPT_HEADER_LBA
    cmp x22, x23
    b.ne gpt_fail_hdr_lba

    // Read partition entry array LBA
    ldr x22, [x20, #HDR_PART_ENTRY_LBA]
    adrp x23, g_gpt_part_entry_lba
    add x23, x23, :lo12:g_gpt_part_entry_lba
    str x22, [x23]

    // Read partition count
    ldr w22, [x20, #HDR_PART_COUNT]
    cmp w22, #GPT_PART_COUNT
    b.ne gpt_fail_part_count
    adrp x23, g_gpt_part_count
    add x23, x23, :lo12:g_gpt_part_count
    str w22, [x23]

    // Read partition entry size
    ldr w22, [x20, #HDR_PART_ENTRY_SZ]
    cmp w22, #GPT_PART_ENTRY_SIZE
    b.ne gpt_fail_part_size

    // Read first/last usable LBA
    ldr x22, [x20, #HDR_FIRST_USABLE]
    adrp x23, g_gpt_first_usable
    add x23, x23, :lo12:g_gpt_first_usable
    str x22, [x23]

    ldr x22, [x20, #HDR_LAST_USABLE]
    adrp x23, g_gpt_last_usable
    add x23, x23, :lo12:g_gpt_last_usable
    str x22, [x23]

    // Read partition array CRC32
    ldr w22, [x20, #HDR_PART_ARRAY_CRC]

    // ---- Read Partition Entry Array ----
    mov x0, x22
    mov x1, x21
    mov x2, #GPT_PART_ARRAY_BLOCKS
    bl mmc_read_block
    cmp x0, #GPT_PART_ARRAY_BLOCKS
    b.ne gpt_fail_array_read

    // Validate partition array CRC32
    mov x0, #0xFFFFFFFF
    mov x1, x21
    mov x2, #GPT_PART_COUNT * GPT_PART_ENTRY_SIZE
    bl gpt_crc32
    mvn w0, w0
    cmp w0, w22
    b.ne gpt_fail_array_crc

    // Mark GPT as valid
    adrp x22, g_gpt_valid
    add x22, x22, :lo12:g_gpt_valid
    mov x23, #1
    str x23, [x22]

    add sp, sp, #GPT_BLOCK_SIZE + GPT_BLOCK_SIZE + GPT_PART_ARRAY_BLOCKS * GPT_BLOCK_SIZE
    mov x0, #0
    b gpt_done

gpt_fail_mbr_read:
    adr x0, msg_mbr_read
    bl uart_puts
    mov x0, #-1
    b gpt_cleanup
gpt_fail_mbr_sig:
    adr x0, msg_mbr_sig
    bl uart_puts
    mov x0, #-2
    b gpt_cleanup
gpt_fail_mbr_type:
    adr x0, msg_mbr_type
    bl uart_puts
    mov x0, #-3
    b gpt_cleanup
gpt_fail_hdr_read:
    adr x0, msg_hdr_read
    bl uart_puts
    mov x0, #-4
    b gpt_cleanup
gpt_fail_hdr_sig:
    adr x0, msg_hdr_sig
    bl uart_puts
    mov x0, #-5
    b gpt_cleanup
gpt_fail_hdr_rev:
    adr x0, msg_hdr_rev
    bl uart_puts
    mov x0, #-6
    b gpt_cleanup
gpt_fail_hdr_size:
    adr x0, msg_hdr_size
    bl uart_puts
    mov x0, #-7
    b gpt_cleanup
gpt_fail_hdr_crc:
    adr x0, msg_hdr_crc
    bl uart_puts
    mov x0, #-8
    b gpt_cleanup
gpt_fail_hdr_lba:
    adr x0, msg_hdr_lba
    bl uart_puts
    mov x0, #-9
    b gpt_cleanup
gpt_fail_part_count:
    adr x0, msg_part_count
    bl uart_puts
    mov x0, #-10
    b gpt_cleanup
gpt_fail_part_size:
    adr x0, msg_part_size
    bl uart_puts
    mov x0, #-11
    b gpt_cleanup
gpt_fail_array_read:
    adr x0, msg_array_read
    bl uart_puts
    mov x0, #-12
    b gpt_cleanup
gpt_fail_array_crc:
    adr x0, msg_array_crc
    bl uart_puts
    mov x0, #-13
    b gpt_cleanup

gpt_cleanup:
    add sp, sp, #GPT_BLOCK_SIZE + GPT_BLOCK_SIZE + GPT_PART_ARRAY_BLOCKS * GPT_BLOCK_SIZE
gpt_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size gpt_init, . - gpt_init

// ------------------------------------------------------------
// gpt_crc32(crc, data, len) -> x0
//   CRC-32/ISO-HDLC (polynomial 0xEDB88320, reflected).
// ------------------------------------------------------------
.global gpt_crc32
.type gpt_crc32, @function
gpt_crc32:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0                      // crc
    mov x20, x1                      // data
    mov x21, x2                      // len

    mov w22, #CRC32_POLY_LO
    movk w22, #CRC32_POLY_HI, lsl #16

    cbz x21, 3f
1:
    ldrb w23, [x20], #1
    eor w19, w19, w23
    mov w24, #8
2:
    tbz w19, #0, 4f
    lsr w19, w19, #1
    eor w19, w19, w22
    b 5f
4:
    lsr w19, w19, #1
5:
    subs w24, w24, #1
    b.ne 2b
    subs x21, x21, #1
    b.ne 1b
3:
    mov x0, x19

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size gpt_crc32, . - gpt_crc32

// ------------------------------------------------------------
// gpt_find_partition(name_ptr, name_len) -> x0 (first_lba or <0 error)
//   Searches partition entry array for matching UTF-16LE name.
//   name_ptr points to ASCII string; converted to UTF-16LE for compare.
// ------------------------------------------------------------
.global gpt_find_partition
.type gpt_find_partition, @function
gpt_find_partition:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // name_ptr (ASCII)
    mov x20, x1                      // name_len

    // Check GPT initialized
    adrp x21, g_gpt_valid
    add x21, x21, :lo12:g_gpt_valid
    ldr x22, [x21]
    cbz x22, find_not_init

    // Read partition array if not cached (for now, re-read)
    // In future, could cache in BSS. For now, read on demand.
    sub sp, sp, #GPT_PART_ARRAY_BLOCKS * GPT_BLOCK_SIZE
    mov x21, sp

    adrp x22, g_gpt_part_entry_lba
    add x22, x22, :lo12:g_gpt_part_entry_lba
    ldr x22, [x22]
    mov x0, x22
    mov x1, x21
    mov x2, #GPT_PART_ARRAY_BLOCKS
    bl mmc_read_block
    cmp x0, #GPT_PART_ARRAY_BLOCKS
    b.ne find_read_fail

    adrp x22, g_gpt_part_count
    add x22, x22, :lo12:g_gpt_part_count
    ldr w22, [x22]
    mov x23, #0                      // entry index

find_loop:
    cmp x23, x22
    b.hs find_not_found

    // Calculate entry offset: index * 128
    mov x24, #GPT_PART_ENTRY_SIZE
    mul x24, x23, x24
    add x24, x21, x24                // x24 = entry pointer

    // Check if entry is unused (type GUID all zeros)
    ldr x25, [x24, #ENT_TYPE_GUID]
    ldr x26, [x24, #ENT_TYPE_GUID + 8]
    orr x27, x25, x26
    cbz x27, find_next

    // Compare name: entry name is UTF-16LE at ENT_NAME (72 bytes = 36 chars)
    // Convert ASCII input to UTF-16LE and compare
    mov x25, #0                      // char index
find_name_loop:
    cmp x25, x20
    b.hs find_name_match             // all input chars matched

    // Read UTF-16LE char from entry
    add x26, x24, #ENT_NAME
    add x26, x26, x25, lsl #1
    ldrh w26, [x26]

    // Read ASCII char from input
    ldrb w27, [x19, x25]

    // Compare (ASCII to UTF-16LE: high byte should be 0)
    cmp w26, w27
    b.ne find_next

    // Check high byte is 0
    ubfx w28, w26, #8, #8
    cbnz w28, find_next

    add x25, x25, #1
    b find_name_loop

find_name_match:
    // Check entry name ends here (next UTF-16 char is 0)
    add x26, x24, #ENT_NAME
    add x26, x26, x25, lsl #1
    ldrh w26, [x26]
    cbz w26, found_partition

    // If input exhausted but entry has more chars, not a match
    b find_next

found_partition:
    // Return first_lba
    ldr x0, [x24, #ENT_FIRST_LBA]
    b find_done

find_next:
    add x23, x23, #1
    b find_loop

find_not_found:
    add sp, sp, #GPT_PART_ARRAY_BLOCKS * GPT_BLOCK_SIZE
    mov w0, #ENOENT
    b find_done

find_not_init:
    mov w0, #EINVAL
    b find_done

find_read_fail:
    add sp, sp, #GPT_PART_ARRAY_BLOCKS * GPT_BLOCK_SIZE
    mov w0, #EIO
    b find_done

find_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size gpt_find_partition, . - gpt_find_partition

// ------------------------------------------------------------
// gpt_list_partitions() -> void
//   Prints all valid partitions via UART.
// ------------------------------------------------------------
.global gpt_list_partitions
.type gpt_list_partitions, @function
gpt_list_partitions:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    // Check GPT initialized
    adrp x19, g_gpt_valid
    add x19, x19, :lo12:g_gpt_valid
    ldr x20, [x19]
    cbz x20, list_not_init

    // Read partition array
    sub sp, sp, #GPT_PART_ARRAY_BLOCKS * GPT_BLOCK_SIZE
    mov x20, sp

    adrp x21, g_gpt_part_entry_lba
    add x21, x21, :lo12:g_gpt_part_entry_lba
    ldr x21, [x21]
    mov x0, x21
    mov x1, x20
    mov x2, #GPT_PART_ARRAY_BLOCKS
    bl mmc_read_block
    cmp x0, #GPT_PART_ARRAY_BLOCKS
    b.ne list_read_fail

    adrp x21, g_gpt_part_count
    add x21, x21, :lo12:g_gpt_part_count
    ldr w21, [x21]
    mov x22, #0

list_loop:
    cmp x22, x21
    b.hs list_done

    // Calculate entry offset
    mov x23, #GPT_PART_ENTRY_SIZE
    mul x23, x22, x23
    add x23, x20, x23

    // Check if entry is unused (type GUID all zeros)
    ldr x24, [x23, #ENT_TYPE_GUID]
    ldr x25, [x23, #ENT_TYPE_GUID + 8]
    orr x26, x24, x25
    cbz x26, list_next

    // Print partition index
    adr x0, msg_part_idx
    bl uart_puts
    mov x0, x22
    bl uart_putdec
    adr x0, msg_colon
    bl uart_puts

    // Print name (UTF-16LE -> ASCII)
    mov x24, #0
list_name_loop:
    add x25, x23, #ENT_NAME
    add x25, x25, x24, lsl #1
    ldrh w25, [x25]
    cbz w25, list_name_done
    ubfx w26, w25, #8, #8
    cbnz w26, list_name_done
    mov w0, w25
    bl uart_putc
    add x24, x24, #1
    cmp x24, #36
    b.lo list_name_loop

list_name_done:
    adr x0, msg_space
    bl uart_puts

    // Print first LBA
    adr x0, msg_start
    bl uart_puts
    ldr x0, [x23, #ENT_FIRST_LBA]
    bl uart_putdec

    adr x0, msg_space
    bl uart_puts

    // Print last LBA
    adr x0, msg_end
    bl uart_puts
    ldr x0, [x23, #ENT_LAST_LBA]
    bl uart_putdec

    adr x0, msg_space
    bl uart_puts

    // Print size in blocks
    adr x0, msg_size
    bl uart_puts
    ldr x24, [x23, #ENT_FIRST_LBA]
    ldr x25, [x23, #ENT_LAST_LBA]
    sub x24, x25, x24
    add x24, x24, #1
    mov x0, x24
    bl uart_putdec

    adr x0, msg_crlf
    bl uart_puts

list_next:
    add x22, x22, #1
    b list_loop

list_done:
    add sp, sp, #GPT_PART_ARRAY_BLOCKS * GPT_BLOCK_SIZE
    b list_exit

list_not_init:
    adr x0, msg_not_init
    bl uart_puts
    b list_exit

list_read_fail:
    add sp, sp, #GPT_PART_ARRAY_BLOCKS * GPT_BLOCK_SIZE
    adr x0, msg_read_fail
    bl uart_puts
    b list_exit

list_exit:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size gpt_list_partitions, . - gpt_list_partitions

.section .rodata
msg_mbr_read:
    .asciz "GPT: MBR read failed\r\n"
msg_mbr_sig:
    .asciz "GPT: bad MBR signature\r\n"
msg_mbr_type:
    .asciz "GPT: not protective MBR\r\n"
msg_hdr_read:
    .asciz "GPT: header read failed\r\n"
msg_hdr_sig:
    .asciz "GPT: bad header signature\r\n"
msg_hdr_rev:
    .asciz "GPT: unsupported revision\r\n"
msg_hdr_size:
    .asciz "GPT: header too small\r\n"
msg_hdr_crc:
    .asciz "GPT: header CRC mismatch\r\n"
msg_hdr_lba:
    .asciz "GPT: header LBA mismatch\r\n"
msg_part_count:
    .asciz "GPT: unexpected partition count\r\n"
msg_part_size:
    .asciz "GPT: unexpected entry size\r\n"
msg_array_read:
    .asciz "GPT: partition array read failed\r\n"
msg_array_crc:
    .asciz "GPT: partition array CRC mismatch\r\n"
msg_not_init:
    .asciz "GPT: not initialized\r\n"
msg_read_fail:
    .asciz "GPT: partition array read failed\r\n"
msg_part_idx:
    .asciz "  ["
msg_colon:
    .asciz "] "
msg_space:
    .asciz " "
msg_start:
    .asciz "start="
msg_end:
    .asciz " end="
msg_size:
    .asciz " size="
msg_crlf:
    .asciz "\r\n"