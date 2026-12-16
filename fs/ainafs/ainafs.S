// fs/ainafs/ainafs.S — AINA-FS core implementation.
// 
// On-disk format (little-endian):
//
// Superblock (block 0, 4 KiB):
//   0x000   u32  magic          0x41494E41 ("AINA")
//   0x004   u32  version        1
//   0x008   u32  block_size     4096
//   0x00C   u32  flags          (0 = clean, 1 = dirty)
//   0x010   u64  total_blocks   total filesystem blocks
//   0x018   u64  inode_table_lba   start LBA of inode table
//   0x020   u32  inode_count    number of inodes
//   0x024   u32  inode_size     256
//   0x028   u64  block_bitmap_lba  start LBA of block bitmap
//   0x030   u32  block_bitmap_blocks  blocks occupied by bitmap
//   0x034   u64  root_inode     root directory inode number (2)
//   0x03C   u32  crc32          CRC32 of superblock bytes [0,0x3C) (excluding this field)
//   0x040   ...  reserved/padding to 4096
//
// Inode (256 bytes each, packed in inode table):
//   0x00   u16  mode            file type + permissions
//   0x02   u16  uid
//   0x04   u32  size            file size in bytes
//   0x08   u32  atime
//   0x0C   u32  mtime
//   0x10   u32  ctime
//   0x14   u32  links           hard link count
//   0x18   u32  blocks          blocks allocated
//   0x1C   u32  flags           (0 = regular, 1 = directory, 2 = symlink)
//   0x20   u64  direct[12]      direct block pointers (4 KiB FS-block idx, 0 = hole)
//   0x80   u64  indirect1       single indirect block (FS-block idx)
//   0x88   u64  indirect2       double indirect block (FS-block idx)
//   0x90   u64  indirect3       triple indirect block (FS-block idx)
//   0x98   ...  reserved/padding to 256
//
// Directory entry (variable, packed):
//   u64  inode          inode number
//   u8   name_len       length of name (0 = end of directory)
//   u8   file_type      1=file, 2=dir, 3=symlink
//   u16  reserved
//   char name[name_len]  name (not null-terminated)
//
// Block bitmap: 1 bit per block (0 = free, 1 = used), starts at block_bitmap_lba
//
// Block size: 4096 bytes
// Inode size: 256 bytes
// Inodes per block: 16
// Direct blocks per inode: 12
// Indirect blocks per block: 512 (4096/8)
// Max file size: 12*4K + 512*4K + 512^2*4K + 512^3*4K ≈ 512 GB

.equ AINAFS_MAGIC,       0x41494E41
.equ AINAFS_VERSION,     1
.equ AINAFS_BLOCK_SIZE,  4096
.equ AINAFS_INODE_SIZE,  256
.equ AINAFS_INODES_PER_BLOCK, 16
.equ AINAFS_DIRECT_BLOCKS, 12
.equ AINAFS_INDIRECT_PER_BLOCK, 512

// Inode mode flags
.equ IFMT,   0xF000
.equ IFREG,  0x8000
.equ IFDIR,  0x4000
.equ IFLNK,  0xA000

// Inode flags
.equ IFLAG_REG,  0
.equ IFLAG_DIR,  1
.equ IFLAG_LNK,  2

// Error codes
.equ ENOENT, -2
.equ EIO,    -5
.equ ENOSPC, -28
.equ EEXIST, -17
.equ ENOTDIR, -20
.equ EISDIR, -21
.equ EINVAL, -22

.section .bss
.align 8
// Scratch buffers for indirect pointers (avoid stack overflow for ind2/ind3)
.global g_afs_ind_scratch
g_afs_ind_scratch:
    .skip 3 * 4096

.global g_fs_mounted
g_fs_mounted:
    .zero 8

.global g_fs_superblock_lba
g_fs_superblock_lba:
    .zero 8

.global g_fs_total_blocks
g_fs_total_blocks:
    .zero 8

.global g_fs_inode_table_lba
g_fs_inode_table_lba:
    .zero 8

.global g_fs_inode_count
g_fs_inode_count:
    .zero 4

.global g_fs_block_bitmap_lba
g_fs_block_bitmap_lba:
    .zero 8

.global g_fs_block_bitmap_blocks
g_fs_block_bitmap_blocks:
    .zero 4

.global g_fs_root_inode
g_fs_root_inode:
    .zero 8

.section .text
.align 4

// ------------------------------------------------------------
// afs_read_fs_block(fsblk=x0, dst=x1) -> x0 (8 sectors or <0 error)
// afs_write_fs_block(fsblk=x0, src=x1) -> x0 (8 sectors or <0 error)
//
// All on-disk pointers in this filesystem (superblock fields, inode
// direct/indirect entries, bitmap positions) are 4 KiB FS-block indices
// relative to the partition start, while mmc_read_block/mmc_write_block
// take 512-byte sector LBAs. Every FS-block transfer MUST go through
// these helpers: sector = g_fs_superblock_lba + fsblk*8, count = 8.
// (Passing an FS-block index straight to the MMC driver reads/writes
// 512 bytes at the wrong sector - the audit's #34 item 1.)
// ------------------------------------------------------------
.global afs_read_fs_block
.type afs_read_fs_block, @function
afs_read_fs_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0                      // fsblk
    mov x20, x1                      // dst

    adrp x0, g_fs_superblock_lba
    add x0, x0, :lo12:g_fs_superblock_lba
    ldr x0, [x0]                     // partition base (sectors)
    lsl x1, x19, #3                  // fsblk * 8 sectors
    add x0, x0, x1
    mov x1, x20
    mov x2, #8
    bl mmc_read_block

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_read_fs_block, . - afs_read_fs_block

.global afs_write_fs_block
.type afs_write_fs_block, @function
afs_write_fs_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0                      // fsblk
    mov x20, x1                      // src

    adrp x0, g_fs_superblock_lba
    add x0, x0, :lo12:g_fs_superblock_lba
    ldr x0, [x0]                     // partition base (sectors)
    lsl x1, x19, #3                  // fsblk * 8 sectors
    add x0, x0, x1
    mov x1, x20
    mov x2, #8
    bl mmc_write_block

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_write_fs_block, . - afs_write_fs_block

// ------------------------------------------------------------
// afs_mount(partition_lba, partition_blocks) -> x0 (0=ok, <0=error)
//   Reads superblock, validates magic/CRC, caches key fields.
// ------------------------------------------------------------
.global afs_mount
.type afs_mount, @function
afs_mount:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // partition_lba
    mov x20, x1                      // partition_blocks

    // Allocate temp buffer for superblock (on stack)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x21, sp                      // buffer

    // Read superblock: FS block 0 = 8 sectors at partition_lba.
    // (g_fs_superblock_lba is not stored yet, so read directly here.)
    mov x0, x19
    mov x1, x21
    mov x2, #8
    bl mmc_read_block
    cmp x0, #8
    b.ne mount_read_fail

    // Verify magic
    ldr w22, [x21, #0x000]
    mov w23, #0x4E41
    movk w23, #0x4149, lsl #16
    cmp w22, w23
    b.ne mount_magic_fail

    // Verify version
    ldr w22, [x21, #0x004]
    cmp w22, #AINAFS_VERSION
    b.ne mount_version_fail

    // Verify block size
    ldr w22, [x21, #0x008]
    cmp w22, #AINAFS_BLOCK_SIZE
    b.ne mount_blocksize_fail

    // CRC32 check: compute CRC32 of superblock excluding the crc32 field at 0x03C
    // Superblock is 64 bytes (0x000-0x03F), crc32 field at 0x03C-0x03F
    mov x0, #0xFFFFFFFF
    mov x1, x21                      // superblock buffer
    mov x2, #0x3C                    // length before crc32 field (60 bytes)
    bl afs_crc32
    mvn w0, w0                       // final xor
    ldr w22, [x21, #0x03C]           // stored crc32
    cmp w0, w22
    b.ne mount_crc_fail

    // Cache superblock fields
    ldr x22, [x21, #0x010]           // total_blocks
    ldr x23, [x21, #0x018]           // inode_table_lba
    ldr w24, [x21, #0x020]           // inode_count
    ldr x25, [x21, #0x028]           // block_bitmap_lba
    ldr w26, [x21, #0x030]           // block_bitmap_blocks
    ldr x27, [x21, #0x034]           // root_inode

    adrp x0, g_fs_superblock_lba
    add x0, x0, :lo12:g_fs_superblock_lba
    str x19, [x0]

    adrp x0, g_fs_total_blocks
    add x0, x0, :lo12:g_fs_total_blocks
    str x22, [x0]

    adrp x0, g_fs_inode_table_lba
    add x0, x0, :lo12:g_fs_inode_table_lba
    str x23, [x0]

    adrp x0, g_fs_inode_count
    add x0, x0, :lo12:g_fs_inode_count
    str w24, [x0]

    adrp x0, g_fs_block_bitmap_lba
    add x0, x0, :lo12:g_fs_block_bitmap_lba
    str x25, [x0]

    adrp x0, g_fs_block_bitmap_blocks
    add x0, x0, :lo12:g_fs_block_bitmap_blocks
    str w26, [x0]

    adrp x0, g_fs_root_inode
    add x0, x0, :lo12:g_fs_root_inode
    str x27, [x0]

    adrp x0, g_fs_mounted
    add x0, x0, :lo12:g_fs_mounted
    mov x1, #1
    str x1, [x0]

    mov x0, #0
    b mount_done

mount_read_fail:
    mov x0, #EIO
    b mount_done
mount_magic_fail:
    mov x0, #EINVAL
    b mount_done
mount_version_fail:
    mov x0, #EINVAL
    b mount_done
mount_blocksize_fail:
    mov x0, #EINVAL
    b mount_done
mount_crc_fail:
    mov x0, #EINVAL
    b mount_done

mount_done:
    add sp, sp, #AINAFS_BLOCK_SIZE
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_mount, . - afs_mount

// ------------------------------------------------------------
// afs_read_inode(inode_num, buffer) -> x0 (0=ok, <0=error)
//   Reads inode from inode table.
// ------------------------------------------------------------
.global afs_read_inode
.type afs_read_inode, @function
afs_read_inode:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // inode_num
    mov x20, x1                      // buffer

    // Check mounted
    adrp x21, g_fs_mounted
    add x21, x21, :lo12:g_fs_mounted
    ldr x22, [x21]
    cbz x22, read_inode_not_mounted

    // Check inode range
    adrp x21, g_fs_inode_count
    add x21, x21, :lo12:g_fs_inode_count
    ldr w22, [x21]
    cmp x19, x22
    b.hs read_inode_oob

    // Calculate inode LBA: inode_table_lba + (inode_num * inode_size) / block_size
    // inode_size = 256, block_size = 4096 => 16 inodes per block
    // block_offset = inode_num / 16
    // inode_offset_in_block = (inode_num % 16) * 256
    lsr x21, x19, #4                 // inode_num / 16
    and x22, x19, #15                // inode_num % 16
    lsl x22, x22, #8                 // * 256

    adrp x23, g_fs_inode_table_lba
    add x23, x23, :lo12:g_fs_inode_table_lba
    ldr x23, [x23]
    add x21, x23, x21                // LBA of block containing inode

    // Read the block (x21 is an FS-block index; helper translates)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x21
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne read_inode_read_fail

    // Copy inode to destination buffer
    add x24, x23, x22                // source inode in block
    mov x0, x20
    mov x1, x24
    mov x2, #AINAFS_INODE_SIZE
    bl memcpy

    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #0
    b read_inode_done

read_inode_not_mounted:
    mov x0, #EINVAL
    b read_inode_done
read_inode_oob:
    mov x0, #ENOENT
    b read_inode_done
read_inode_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b read_inode_done

read_inode_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_read_inode, . - afs_read_inode

// ------------------------------------------------------------
// afs_write_inode(inode_num, buffer) -> x0 (0=ok, <0=error)
//   Writes inode to inode table.
// ------------------------------------------------------------
.global afs_write_inode
.type afs_write_inode, @function
afs_write_inode:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // inode_num
    mov x20, x1                      // buffer

    // Check mounted
    adrp x21, g_fs_mounted
    add x21, x21, :lo12:g_fs_mounted
    ldr x22, [x21]
    cbz x22, write_inode_not_mounted

    // Check inode range
    adrp x21, g_fs_inode_count
    add x21, x21, :lo12:g_fs_inode_count
    ldr w22, [x21]
    cmp x19, x22
    b.hs write_inode_oob

    // Calculate inode LBA (same as read)
    lsr x21, x19, #4
    and x22, x19, #15
    lsl x22, x22, #8

    adrp x23, g_fs_inode_table_lba
    add x23, x23, :lo12:g_fs_inode_table_lba
    ldr x23, [x23]
    add x21, x23, x21

    // Read-modify-write the block (x21 is an FS-block index)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x21
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne write_inode_read_fail

    // Copy inode from source to block buffer
    add x24, x23, x22
    mov x0, x24
    mov x1, x20
    mov x2, #AINAFS_INODE_SIZE
    bl memcpy

    // Write block back
    mov x0, x21
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne write_inode_write_fail

    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #0
    b write_inode_done

write_inode_not_mounted:
    mov x0, #EINVAL
    b write_inode_done
write_inode_oob:
    mov x0, #ENOENT
    b write_inode_done
write_inode_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b write_inode_done
write_inode_write_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b write_inode_done

write_inode_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_write_inode, . - afs_write_inode

// ------------------------------------------------------------
// afs_alloc_block() -> x0 (block LBA or <0 error)
//   Allocates a free block from bitmap.
// ------------------------------------------------------------
.global afs_alloc_block
.type afs_alloc_block, @function
afs_alloc_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    // Check mounted
    adrp x19, g_fs_mounted
    add x19, x19, :lo12:g_fs_mounted
    ldr x20, [x19]
    cbz x20, alloc_block_not_mounted

    // Get bitmap info
    adrp x19, g_fs_block_bitmap_lba
    add x19, x19, :lo12:g_fs_block_bitmap_lba
    ldr x20, [x19]                   // bitmap LBA

    adrp x21, g_fs_block_bitmap_blocks
    add x21, x21, :lo12:g_fs_block_bitmap_blocks
    ldr w21, [x21]                   // bitmap blocks

    adrp x22, g_fs_total_blocks
    add x22, x22, :lo12:g_fs_total_blocks
    ldr x23, [x22]                   // total blocks

    // Scan bitmap blocks for a free bit
    mov x24, #0                      // current block index
    mov x25, #0                      // current bit index

scan_bitmap_blocks:
    cmp x24, x21
    b.hs alloc_block_full

    // Read bitmap block (x20 + x24 is an FS-block index)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x26, sp
    mov x0, x20
    add x0, x0, x24
    mov x1, x26
    bl afs_read_fs_block
    cmp x0, #8
    b.ne alloc_block_read_fail

    // Scan bits in this block
    mov x27, x26                     // bitmap buffer
    mov x28, #0                      // byte offset in block

scan_bytes:
    cmp x28, #AINAFS_BLOCK_SIZE
    b.hs next_bitmap_block

    ldrb w29, [x27, x28]
    cmp w29, #0xFF
    beq byte_full

    // Found a byte with at least one free bit
    // Find first zero bit
    mov x30, #0
find_bit:
    tbz w29, 0, found_bit
    lsr w29, w29, #1
    add x30, x30, #1
    cmp x30, #8
    b.ne find_bit

byte_full:
    add x28, x28, #1
    b scan_bytes

found_bit:
    // Calculate absolute block number
    // block = (bitmap_block * block_size * 8) + byte_offset * 8 + bit_offset
    mov x0, x24
    lsl x0, x0, #15                  // * 32768 (block_size * 8)
    add x0, x0, x28
    lsl x0, x0, #3                   // * 8
    add x0, x0, x30

    // Check against total blocks
    cmp x0, x23
    b.hs next_bitmap_block

    // Mark bit as used
    mov w29, #1
    lsl w29, w29, w30
    ldrb w30, [x27, x28]
    orr w29, w29, w30
    strb w29, [x27, x28]

    // Save block LBA in x22 (callee-saved) so the mmc_write_block
    // call below does not clobber the return value.
    mov x22, x0

    // Write bitmap block back
    mov x0, x20
    add x0, x0, x24
    mov x1, x26
    bl afs_write_fs_block
    cmp x0, #8
    b.ne alloc_block_write_fail

    // Restore x0 with the block LBA for the return value.
    mov x0, x22

    add sp, sp, #AINAFS_BLOCK_SIZE
    b alloc_block_done

next_bitmap_block:
    add sp, sp, #AINAFS_BLOCK_SIZE     // release bitmap block buffer
    add x24, x24, #1
    b scan_bitmap_blocks

alloc_block_full:
    mov x0, #ENOSPC
    b alloc_block_done

alloc_block_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b alloc_block_done

alloc_block_write_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b alloc_block_done

alloc_block_not_mounted:
    mov x0, #EINVAL

alloc_block_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_alloc_block, . - afs_alloc_block

// ------------------------------------------------------------
// afs_free_block(block_lba) -> x0 (0=ok, <0=error)
//   Frees a block in the bitmap.
// ------------------------------------------------------------
.global afs_free_block
.type afs_free_block, @function
afs_free_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0                      // block_lba

    // Check mounted
    adrp x20, g_fs_mounted
    add x20, x20, :lo12:g_fs_mounted
    ldr x21, [x20]
    cbz x21, free_block_not_mounted

    // Get bitmap info
    adrp x20, g_fs_block_bitmap_lba
    add x20, x20, :lo12:g_fs_block_bitmap_lba
    ldr x20, [x20]

    adrp x21, g_fs_block_bitmap_blocks
    add x21, x21, :lo12:g_fs_block_bitmap_blocks
    ldr w21, [x21]

    // Calculate bitmap block and bit
    // blocks_per_bitmap_block = block_size * 8 = 32768
    lsr x22, x19, #15                // bitmap block index
    and x23, x19, #0x7FFF            // bit within bitmap block
    lsr x24, x23, #3                 // byte offset
    and x25, x23, #7                 // bit offset

    cmp x22, x21
    b.hs free_block_oob

    // Read bitmap block (x20 + x22 is an FS-block index)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x26, sp
    mov x0, x20
    add x0, x0, x22
    mov x1, x26
    bl afs_read_fs_block
    cmp x0, #8
    b.ne free_block_read_fail

    // Clear the bit
    ldrb w27, [x26, x24]
    mov w28, #1
    lsl x28, x28, x25
    mvn w28, w28
    and w27, w27, w28
    strb w27, [x26, x24]

    // Write back
    mov x0, x20
    add x0, x0, x22
    mov x1, x26
    bl afs_write_fs_block
    cmp x0, #8
    b.ne free_block_write_fail

    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #0
    b free_block_done

free_block_not_mounted:
    mov x0, #EINVAL
    b free_block_done
free_block_oob:
    mov x0, #EINVAL
    b free_block_done
free_block_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b free_block_done
free_block_write_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b free_block_done

free_block_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_free_block, . - afs_free_block

// ------------------------------------------------------------
// afs_lookup(dir_inode, name, name_len) -> x0 (inode_num or <0 error)
//   Looks up a name in a directory.
// ------------------------------------------------------------
.global afs_lookup
.global afs_read_dir
.type afs_lookup, @function
afs_lookup:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // dir_inode
    mov x20, x1                      // name
    mov x21, x2                      // name_len

    // Read directory inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x22, sp
    mov x0, x19
    mov x1, x22
    bl afs_read_inode
    cbnz x0, lookup_fail

    // Verify it's a directory
    ldrh w23, [x22, #0x1C]           // flags
    cmp w23, #IFLAG_DIR
    b.ne lookup_not_dir

    // Iterate through direct blocks
    mov x24, #0
lookup_loop:
    cmp x24, #AINAFS_DIRECT_BLOCKS
    b.hs lookup_not_found

    // Compute direct block offset: 0x20 + x24*8
    mov x27, #8
    mul x27, x24, x27
    add x27, x27, #0x20
    ldr x23, [x22, x27]              // direct block LBA
    cbz x23, lookup_advance_block    // no buffer held for this block

    // Read directory block (x23 is an FS-block index)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x25, sp
    mov x0, x23
    mov x1, x25
    bl afs_read_fs_block
    cmp x0, #8
    b.ne lookup_read_fail

    // Scan directory entries
    mov x26, #0                      // current offset in block (x25 = buf)
lookup_scan:
    cmp x26, #AINAFS_BLOCK_SIZE
    b.hs lookup_next_block

    ldr x27, [x25, x26]              // inode number
    // name_len at offset + 8
    add x28, x25, x26
    add x28, x28, #8
    ldrb w28, [x28]
    cbz w28, lookup_next_block       // name_len=0: end of entries in block
    cbz x27, lookup_next_entry       // tombstone (unlink/rename removed the
                                     // entry): skip it by name_len instead
                                     // of ending the scan (#53 mkdir/rename)

    cmp w28, w21
    b.ne lookup_next_entry

    // Compare name: name starts at offset + 12
    add x29, x25, x26
    add x29, x29, #12
    mov x0, x29
    mov x1, x20
    mov x2, x21
    bl memcmp
    cbz x0, lookup_found

lookup_next_entry:
    // Next entry: 12 + name_len (aligned to 4)
    add x30, x28, #12
    add x30, x30, #3
    and x30, x30, #-4
    add x26, x26, x30
    b lookup_scan

lookup_next_block:
    add sp, sp, #AINAFS_BLOCK_SIZE   // release this block's buffer
lookup_advance_block:
    add x24, x24, #1
    b lookup_loop

lookup_found:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, x27
    b lookup_done

lookup_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b lookup_done

lookup_not_dir:
    mov x0, #ENOTDIR
    b lookup_done

lookup_not_found:
    mov x0, #ENOENT                // x0 held stale 0 from afs_read_inode
    b lookup_done

lookup_done:
    add sp, sp, #AINAFS_INODE_SIZE
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

lookup_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_lookup, . - afs_lookup

// afs_read_dir(dir_inode=x0, out=x1, cap=x2) -> bytes written / -errno
// Enumerates a directory's live entries (skips tombstones and "."/"..")
// into fixed 64-byte records: name[56] NUL-padded, inode u32 @56,
// file_type u32 @60 (1=file, 2=dir, 3=symlink). Stops silently when the
// output capacity is exhausted (partial listing). Mirror of afs_lookup's
// block/entry scan, limited to the 12 direct blocks like all dir ops.
.type afs_read_dir, @function
afs_read_dir:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // dir inode
    mov x20, x1                      // out base
    mov x21, x2                      // cap bytes
    mov x22, #0                      // bytes written

    sub sp, sp, #AINAFS_INODE_SIZE
    mov x23, sp                      // inode scratch
    mov x0, x19
    mov x1, x23
    bl afs_read_inode
    cbnz x0, readdir_fail_inode
    ldrh w9, [x23, #0x1C]
    cmp w9, #IFLAG_DIR
    b.ne readdir_notdir

    mov x24, #0                      // direct block index
readdir_block_loop:
    cmp x24, #AINAFS_DIRECT_BLOCKS
    b.hs readdir_done
    mov x27, #8
    mul x27, x24, x27
    add x27, x27, #0x20
    ldr x11, [x23, x27]              // direct block LBA
    cbz x11, readdir_adv_block
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x25, sp                      // block buffer
    mov x0, x11
    mov x1, x25
    bl afs_read_fs_block
    cmp x0, #8
    b.ne readdir_fail_block
    mov x26, #0                      // entry offset in block
readdir_scan:
    add x27, x26, #12
    cmp x27, #AINAFS_BLOCK_SIZE
    b.hi readdir_pop_block
    ldr x27, [x25, x26]              // entry inode
    add x11, x25, x26
    ldrb w28, [x11, #8]              // name_len
    cbz w28, readdir_pop_block       // end of entries in this block
    cbz x27, readdir_advance         // tombstone: skip
    cmp w28, #1
    b.ne readdir_check_dd
    ldrb w10, [x11, #12]
    cmp w10, #0x2E                   // '.'
    b.eq readdir_advance
    b readdir_emit
readdir_check_dd:
    cmp w28, #2
    b.ne readdir_emit
    ldrb w10, [x11, #12]
    cmp w10, #0x2E
    b.ne readdir_emit
    ldrb w10, [x11, #13]
    cmp w10, #0x2E
    b.ne readdir_emit
    b readdir_advance
readdir_emit:
    add x11, x22, #64
    cmp x11, x21
    b.hi readdir_pop_done            // output full: partial listing
    add x11, x20, x22                // dest record
    mov x12, #0
readdir_zero:
    cmp x12, #64
    b.hs readdir_zero_done
    str xzr, [x11, x12]
    add x12, x12, #8
    b readdir_zero
readdir_zero_done:
    add x14, x25, x26
    add x14, x14, #12                // entry name ptr
    mov x13, #56
    cmp x28, x13
    csel x13, x28, x13, lo           // copy_len = min(name_len, 56)
    mov x12, #0
readdir_copy:
    cmp x12, x13
    b.hs readdir_copy_done
    ldrb w15, [x14, x12]
    strb w15, [x11, x12]
    add x12, x12, #1
    b readdir_copy
readdir_copy_done:
    str w27, [x11, #56]              // inode
    ldurb w12, [x14, #-3]            // file_type (entry +9)
    str w12, [x11, #60]
    add x22, x22, #64
readdir_advance:
    add x26, x26, #12
    add x26, x26, x28
    add x26, x26, #3
    mov x11, #-4
    and x26, x26, x11                // align entry offset up to 4
    b readdir_scan
readdir_pop_block:
    add sp, sp, #AINAFS_BLOCK_SIZE
readdir_adv_block:
    add x24, x24, #1
    b readdir_block_loop
readdir_pop_done:
    add sp, sp, #AINAFS_BLOCK_SIZE
readdir_done:
    mov x0, x22
    add sp, sp, #AINAFS_INODE_SIZE
    b readdir_restore
readdir_notdir:
    mov x0, #ENOTDIR
    b readdir_fail_inode
readdir_fail_block:
    add sp, sp, #AINAFS_BLOCK_SIZE
readdir_fail_inode:
    add sp, sp, #AINAFS_INODE_SIZE
readdir_restore:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_read_dir, . - afs_read_dir

// ------------------------------------------------------------
// afs_create(dir_inode, name, name_len, mode) -> x0 (new_inode or <0 error)
//   Creates a new file or directory.
//   Steps:
//     1. Verify parent is a directory and name doesn't exist
//     2. Allocate a free inode (scan inode table for mode=0)
//     3. Initialize new inode (mode, size=0, links=1, timestamps)
//     4. Allocate a data block for directory entry if parent dir is full
//     5. Add directory entry to parent directory
//     6. Write new inode and updated parent inode
// ------------------------------------------------------------
.global afs_create
.type afs_create, @function
afs_create:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // dir_inode (parent)
    mov x20, x1                      // name
    mov x21, x2                      // name_len
    mov x22, x3                      // mode

    // Check mounted
    adrp x23, g_fs_mounted
    add x23, x23, :lo12:g_fs_mounted
    ldr x24, [x23]
    cbz x24, create_not_mounted

    // Check name_len valid
    cbz x21, create_invalid_name
    cmp x21, #255
    b.hi create_invalid_name

    // Read parent inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x25, sp
    mov x0, x19
    mov x1, x25
    bl afs_read_inode
    cbnz x0, create_parent_read_fail

    // Verify parent is a directory
    ldrh w26, [x25, #0x1C]           // flags
    cmp w26, #IFLAG_DIR
    b.ne create_not_dir

    // Check if name already exists
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl afs_lookup
    cmp x0, #0
    b.ge create_exists               // inode found (>=0)

    // Check mode is file or dir
    and w26, w22, #IFMT
    cmp w26, #IFREG
    beq create_mode_ok
    cmp w26, #IFDIR
    beq create_mode_ok
    mov x0, #EINVAL
    b create_done

create_mode_ok:
    // Allocate a free inode (scan inode table for mode=0).
    // afs_alloc_inode returns inode_num > 0 on success, <0 on error.
    bl afs_alloc_inode
    tbnz x0, #63, create_done
    cbz x0, create_done
    b create_inode_allocated

create_inode_allocated:
    mov x26, x0                      // new_inode_num

    // Initialize new inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x27, sp
    // Zero the inode
    mov x0, x27
    mov x1, #AINAFS_INODE_SIZE
    bl memzero

    // Set mode
    strh w22, [x27, #0x00]
    // uid = 0 (already zero)
    // size = 0 (already zero)
    // timestamps = 0 (already zero)
    // links = 1
    mov w23, #1
    str w23, [x27, #0x14]
    // blocks = 0 (already zero)
    // flags: dir iff (mode & IFMT) == IFDIR. (Previously compared the new
    // inode NUMBER in w26 against IFDIR.)
    and w23, w22, #IFMT
    cmp w23, #IFDIR
    mov w23, #IFLAG_REG
    b.ne create_flags_done
    mov w23, #IFLAG_DIR
create_flags_done:
    str w23, [x27, #0x1C]

    // Write new inode
    mov x0, x26
    mov x1, x27
    bl afs_write_inode
    cbnz x0, create_inode_write_fail

    // Add directory entry to parent
    mov x0, x19                      // parent inode
    mov x1, x20                      // name
    mov x2, x21                      // name_len
    mov x3, x26                      // child inode
    bl afs_add_dir_entry
    cbnz x0, create_dir_entry_fail

    // afs_add_dir_entry persists the updated parent inode itself; a
    // write-back of the stale copy read at entry here would undo it.

    // Success: return new inode number. Release child inode buffer;
    // create_done releases the parent buffer.
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, x26
    b create_done

create_not_mounted:
    mov x0, #EINVAL
    b create_done_nobuf
create_invalid_name:
    mov x0, #EINVAL
    b create_done_nobuf
create_parent_read_fail:
    mov x0, #EIO
    b create_done
create_not_dir:
    mov x0, #ENOTDIR
    b create_done
create_exists:
    mov x0, #EEXIST
    b create_done
create_inode_write_fail:
    add sp, sp, #AINAFS_INODE_SIZE   // release child buffer; done releases parent
    mov x0, #EIO
    b create_done
create_dir_entry_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b create_done

create_done_nobuf:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

create_done:
    add sp, sp, #AINAFS_INODE_SIZE
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_create, . - afs_create

// ------------------------------------------------------------
// afs_alloc_inode() -> x0 (inode_num or <0 error)
//   Scans inode table for a free inode (mode == 0).
//   Returns inode number (1-based, 0 is invalid, 1 is reserved, 2 is root).
// ------------------------------------------------------------
.global afs_alloc_inode
.type afs_alloc_inode, @function
afs_alloc_inode:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    // Check mounted
    adrp x19, g_fs_mounted
    add x19, x19, :lo12:g_fs_mounted
    ldr x20, [x19]
    cbz x20, alloc_inode_not_mounted

    // Get inode table info
    adrp x19, g_fs_inode_table_lba
    add x19, x19, :lo12:g_fs_inode_table_lba
    ldr x20, [x19]                   // inode_table_lba

    adrp x21, g_fs_inode_count
    add x21, x21, :lo12:g_fs_inode_count
    ldr w21, [x21]                   // inode_count

    // Start scanning from inode 3 (0=invalid, 1=reserved, 2=root)
    mov x22, #3
    mov x23, #0                      // cached block buffer (invalid until read)
    mov x24, #-1                     // cached block index (none; forces first read)

alloc_scan_loop:
    cmp x22, x21
    b.hs alloc_inode_full

    // Calculate which block and offset.
    // Inode N lives at slot N (inode_table_lba + N/16 block, (N%16)*256),
    // matching afs_read_inode/afs_write_inode and mkfs (root = slot 2).
    // (Previously used (num-1), so the returned number did not match the
    // slot written by afs_write_inode and could be handed out twice.)
    mov x25, x22
    lsr x26, x25, #4                 // / 16
    and x27, x25, #15                // % 16

    // Check if we need to read a new block
    cmp x26, x24
    beq alloc_check_inode

    // Release previous block buffer (if any) before allocating the next.
    cmn x24, #1
    beq alloc_read_new_block
    add sp, sp, #AINAFS_BLOCK_SIZE
alloc_read_new_block:

    // Read new inode table block (x20 + x26 is an FS-block index)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x28, sp
    mov x0, x20
    add x0, x0, x26
    mov x1, x28
    bl afs_read_fs_block
    cmp x0, #8
    b.ne alloc_inode_read_fail
    mov x23, x28                     // current block buffer
    mov x24, x26                     // current block index
    b alloc_check_inode

alloc_check_inode:
    // Check mode at offset inode_index * 256
    lsl x25, x27, #8                 // * 256
    add x25, x23, x25
    ldrh w29, [x25, #0x00]           // mode
    cbz w29, alloc_inode_found       // mode == 0 means free

    add x22, x22, #1
    b alloc_scan_loop

alloc_inode_found:
    // Mark as allocated by writing a non-zero mode (will be overwritten by caller)
    // We just return the inode number; caller initializes fully
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, x22
    b alloc_inode_done

alloc_inode_full:
    cmn x24, #1
    beq alloc_inode_full_done
    add sp, sp, #AINAFS_BLOCK_SIZE
alloc_inode_full_done:
    mov x0, #ENOSPC
    b alloc_inode_done

alloc_inode_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b alloc_inode_done

alloc_inode_not_mounted:
    mov x0, #EINVAL

alloc_inode_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_alloc_inode, . - afs_alloc_inode

// ------------------------------------------------------------
// afs_add_dir_entry(parent_inode, name, name_len, child_inode) -> x0 (0=ok, <0=error)
//   Adds a directory entry to the parent directory.
//   Allocates a new data block if the directory is full.
// ------------------------------------------------------------
.global afs_add_dir_entry
.type afs_add_dir_entry, @function
afs_add_dir_entry:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // parent_inode
    mov x20, x1                      // name
    mov x21, x2                      // name_len
    mov x22, x3                      // child_inode

    // Check mounted
    adrp x23, g_fs_mounted
    add x23, x23, :lo12:g_fs_mounted
    ldr x24, [x23]
    cbz x24, add_dir_not_mounted

    // Determine child file_type (1=file, 2=dir) from the CHILD inode.
    // (Previously derived from the parent mode, marking every child of a
    // directory as type 2.) x24 holds it for both write paths below.
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x0, x22                      // child_inode
    mov x1, sp
    bl afs_read_inode
    cbnz x0, add_dir_child_read_fail
    ldrh w24, [sp, #0x1C]            // child flags
    add sp, sp, #AINAFS_INODE_SIZE
    cmp w24, #IFLAG_DIR
    mov w24, #1                      // default: file
    b.ne add_dir_child_type_done
    mov w24, #2                      // directory
add_dir_child_type_done:

    // Read parent inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x25, sp
    mov x0, x19
    mov x1, x25
    bl afs_read_inode
    cbnz x0, add_dir_read_fail

    // Verify it's a directory
    ldrh w26, [x25, #0x1C]
    cmp w26, #IFLAG_DIR
    b.ne add_dir_not_dir

    // Try to find space in existing direct blocks
    mov x26, #0
add_dir_find_block:
    cmp x26, #AINAFS_DIRECT_BLOCKS
    b.hs add_dir_need_new_block

    // Compute direct block offset
    mov x27, #8
    mul x27, x26, x27
    add x27, x27, #0x20
    ldr x27, [x25, x27]
    cbz x27, add_dir_need_new_block

    // Read this directory block (x27 is an FS-block index)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x28, sp
    mov x0, x27
    mov x1, x28
    bl afs_read_fs_block
    cmp x0, #8
    b.ne add_dir_read_block_fail

    // Scan for free entry (inode == 0)
    mov x29, x28                     // buffer
    mov x30, #0                      // offset
add_dir_scan:
    cmp x30, #AINAFS_BLOCK_SIZE
    b.hs add_dir_next_block

    ldr x0, [x29, x30]               // inode number
    cbz x0, add_dir_found_space

    // Get name_len to skip to next entry
    add x0, x29, x30
    add x0, x0, #8
    ldrb w0, [x0]
    cbz w0, add_dir_found_space      // name_len=0 = end of valid entries

    // Skip to next entry (12 + name_len, aligned to 4)
    uxtw x0, w0
    add x0, x0, #12
    add x0, x0, #3
    and x0, x0, #-4
    add x30, x30, x0
    b add_dir_scan

add_dir_found_space:
    // Found space at offset x30 in block x28
    // Write directory entry:
    //   inode (8) | name_len (1) | file_type (1) | reserved (2) | name (name_len)
    str x22, [x29, x30]              // child inode
    add x0, x29, x30
    add x0, x0, #8
    strb w21, [x0]                   // name_len
    // file_type: 1=file, 2=dir (computed from child inode into x24)
    add x0, x29, x30
    add x0, x0, #9
    strb w24, [x0]                   // file_type
    // reserved (2 bytes) = 0 (already zero)
    // Copy name
    add x0, x29, x30
    add x0, x0, #12
    mov x1, x20
    mov x2, x21
    bl memcpy

    // Write block back
    mov x0, x27
    mov x1, x28
    bl afs_write_fs_block
    cmp x0, #8
    b.ne add_dir_write_fail

    // Update parent inode size (increase by entry size)
    // Entry size = 12 + name_len (aligned to 4)
    add x0, x21, #12
    add x0, x0, #3
    and x0, x0, #-4
    ldr w30, [x25, #0x04]            // current size
    add w30, w30, w0
    str w30, [x25, #0x04]

    // Persist the parent inode (size bump; new-block path also stores a
    // direct pointer here). Previously never written back.
    add sp, sp, #AINAFS_BLOCK_SIZE   // release block buffer first
    mov x0, x19
    mov x1, x25
    bl afs_write_inode
    cbnz x0, add_dir_parent_write_fail

    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #0
    b add_dir_done

add_dir_next_block:
    add sp, sp, #AINAFS_BLOCK_SIZE
    add x26, x26, #1
    b add_dir_find_block

add_dir_need_new_block:
    // Allocate a new block for directory entries.
    // afs_alloc_block returns LBA > 0 on success, <0 on error.
    bl afs_alloc_block
    tbnz x0, #63, add_dir_alloc_error
    b add_dir_block_allocated

add_dir_alloc_error:
    add sp, sp, #AINAFS_INODE_SIZE
    b add_dir_done

add_dir_block_allocated:
    mov x27, x0                      // new block LBA

    // Find first free direct block slot in parent inode
    mov x28, #0
add_dir_find_slot:
    cmp x28, #AINAFS_DIRECT_BLOCKS
    b.hs add_dir_no_slot

    mov x29, #8
    mul x29, x28, x29
    add x29, x29, #0x20
    ldr x30, [x25, x29]
    cbz x30, add_dir_slot_found
    add x28, x28, #1
    b add_dir_find_slot

add_dir_slot_found:
    // Write new block LBA to inode
    str x27, [x25, x29]

    // Initialize new directory block (zero it)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x29, sp
    mov x0, x29
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero

    // Write first entry at offset 0
    str x22, [x29, #0]               // child inode
    strb w21, [x29, #8]              // name_len
    // file_type (from child inode, x24)
    strb w24, [x29, #9]
    // Copy name
    add x0, x29, #12
    mov x1, x20
    mov x2, x21
    bl memcpy

    // Write new block
    mov x0, x27
    mov x1, x29
    bl afs_write_fs_block
    cmp x0, #8
    b.ne add_dir_write_fail

    // Update parent inode size
    add x0, x21, #12
    add x0, x0, #3
    and x0, x0, #-4
    ldr w30, [x25, #0x04]
    add w30, w30, w0
    str w30, [x25, #0x04]

    // Persist parent inode (new direct pointer + size bump).
    add sp, sp, #AINAFS_BLOCK_SIZE   // release new-block buffer first
    mov x0, x19
    mov x1, x25
    bl afs_write_inode
    cbnz x0, add_dir_parent_write_fail

    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #0
    b add_dir_done

add_dir_no_slot:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #ENOSPC
    b add_dir_done

add_dir_not_mounted:
    mov x0, #EINVAL
    b add_dir_done
add_dir_child_read_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b add_dir_done
add_dir_read_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b add_dir_done
add_dir_not_dir:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #ENOTDIR
    b add_dir_done
add_dir_read_block_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b add_dir_done
add_dir_write_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b add_dir_done
add_dir_parent_write_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b add_dir_done

add_dir_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_add_dir_entry, . - afs_add_dir_entry

// ------------------------------------------------------------
// memzero(dst, len) -> x0 = dst
// ------------------------------------------------------------
.global memzero
.type memzero, @function
memzero:
    cbz x1, 2f
1:
    strb wzr, [x0], #1
    subs x1, x1, #1
    b.ne 1b
2:
    ret
.size memzero, . - memzero

// ------------------------------------------------------------
// afs_read_file(inode_num, offset, buffer, size) -> x0 (bytes read or <0 error)
//   Reads from a file using direct/indirect blocks.
// ------------------------------------------------------------
.global afs_read_file
.type afs_read_file, @function
afs_read_file:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // inode_num
    mov x20, x1                      // offset
    mov x21, x2                      // buffer
    mov x22, x3                      // size

    // Read inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x23, sp
    mov x0, x19
    mov x1, x23
    bl afs_read_inode
    cbnz x0, read_file_fail

    // Check file size
    ldr x24, [x23, #0x04]            // size
    cmp x20, x24
    b.hs read_file_eof

    // Clamp size to file size
    sub x25, x24, x20
    cmp x22, x25
    csel x22, x22, x25, lo

    // Calculate starting block and offset
    lsr x25, x20, #12                // offset / 4096
    and x26, x20, #0xFFF             // offset % 4096

    // Read data from blocks
    mov x27, x21                     // dest buffer
    mov x28, x22                     // remaining bytes
read_file_loop:
    cbz x28, read_file_done

    // Get block LBA for logical block x25.
    // afs_get_block_lba returns 0 for a hole, >0 for a valid LBA.
    mov x0, x19
    mov x1, x25
    bl afs_get_block_lba
    cbz x0, read_file_block_fail
    mov x24, x0                      // block LBA

    // Read block (x24 is an FS-block index)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x29, sp
    mov x0, x24
    mov x1, x29
    bl afs_read_fs_block
    cmp x0, #8
    b.ne read_file_read_fail

    // Copy from block to dest. bytes_this_block goes in x24 (callee-saved):
    // x30 is the link register and holds the return address after memcpy,
    // so keeping the length there corrupted the dest cursor on block 2+.
    mov x24, #AINAFS_BLOCK_SIZE
    sub x24, x24, x26
    cmp x28, x24
    csel x24, x28, x24, lo

    mov x0, x27
    add x1, x29, x26
    mov x2, x24
    bl memcpy

    add x27, x27, x24
    sub x28, x28, x24
    add x25, x25, #1
    mov x26, #0
    add sp, sp, #AINAFS_BLOCK_SIZE
    b read_file_loop

read_file_done:
    mov x0, x22
    b read_file_exit

read_file_eof:
    mov x0, #0
    b read_file_exit

read_file_fail:
    mov x0, #EIO
    b read_file_exit

read_file_block_fail:
    mov x0, #EIO
    b read_file_exit

read_file_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b read_file_exit

read_file_exit:
    add sp, sp, #AINAFS_INODE_SIZE
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_read_file, . - afs_read_file

// ------------------------------------------------------------
// afs_get_block_lba(inode_num, logical_block) -> x0 (physical LBA or 0)
//   Returns the physical LBA for a logical block in a file.
//   Handles direct, single indirect, double indirect, triple indirect.
// ------------------------------------------------------------
.global afs_get_block_lba
.type afs_get_block_lba, @function
afs_get_block_lba:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                      // inode_num
    mov x20, x1                      // logical_block

    // Read inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x21, sp
    mov x0, x19
    mov x1, x21
    bl afs_read_inode
    cbnz x0, get_block_fail

    // Direct blocks (0-11)
    cmp x20, #AINAFS_DIRECT_BLOCKS
    b.hs check_indirect1

    // Compute direct block offset: 0x20 + x20*8
    mov x23, #8
    mul x23, x20, x23
    add x23, x23, #0x20
    ldr x22, [x21, x23]
    mov x0, x22
    b get_block_done

check_indirect1:
    // Single indirect (12 - 12+512)
    sub x20, x20, #AINAFS_DIRECT_BLOCKS
    cmp x20, #AINAFS_INDIRECT_PER_BLOCK
    b.hs check_indirect2

    ldr x22, [x21, #0x80]            // indirect1
    cbz x22, get_block_zero
    // Read indirect block
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x22
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_block_read_fail
    ldr x22, [x23, x20, lsl #3]
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, x22
    b get_block_done

check_indirect2:
    // Double indirect
    sub x20, x20, #AINAFS_INDIRECT_PER_BLOCK
    cmp x20, #(AINAFS_INDIRECT_PER_BLOCK * AINAFS_INDIRECT_PER_BLOCK)
    b.hs check_indirect3

    ldr x22, [x21, #0x88]            // indirect2
    cbz x22, get_block_zero
    // First level
    lsr x23, x20, #9                 // index into first indirect
    and x24, x20, #511               // index into second indirect
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x25, sp
    mov x0, x22
    mov x1, x25
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_block_read_fail
    ldr x22, [x25, x23, lsl #3]
    cbz x22, get_block_zero2
    // Second level
    mov x0, x22
    mov x1, x25
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_block_read_fail
    ldr x22, [x25, x24, lsl #3]
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, x22
    b get_block_done

check_indirect3:
    // Triple indirect: x20 = logical - 524, >= 512*512
    sub x20, x20, #(AINAFS_INDIRECT_PER_BLOCK * AINAFS_INDIRECT_PER_BLOCK)
    ldr x22, [x21, #0x90]            // indirect3
    cbz x22, get_block_zero
    lsr x23, x20, #18                // i3 = rel / 262144
    lsr x24, x20, #9
    and x24, x24, #511               // i2 = (rel / 512) % 512
    and x25, x20, #511               // i1 = rel % 512
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x26, sp
    // Level 3: ind3[i3] -> ind2 block
    mov x0, x22
    mov x1, x26
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_block_read_fail3
    ldr x22, [x26, x23, lsl #3]
    cbz x22, get_block_zero3
    // Level 2: ind2[i2] -> ind1 block
    mov x0, x22
    mov x1, x26
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_block_read_fail3
    ldr x22, [x26, x24, lsl #3]
    cbz x22, get_block_zero3
    // Level 1: ind1[i1] -> data block
    mov x0, x22
    mov x1, x26
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_block_read_fail3
    ldr x22, [x26, x25, lsl #3]
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, x22
    b get_block_done

get_block_zero3:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #0
    b get_block_done

get_block_read_fail3:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #0
    b get_block_done

get_block_zero:
    mov x0, #0
    b get_block_done

get_block_zero2:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #0
    b get_block_done

get_block_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #0
    b get_block_done

get_block_fail:
    mov x0, #0

get_block_done:
    add sp, sp, #AINAFS_INODE_SIZE
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_get_block_lba, . - afs_get_block_lba

// ------------------------------------------------------------
// memcpy(dst, src, len) -> x0 = dst   (#158: 32B ldp/stp main loop
// + 16/8/4/2/1 tails; was a byte-at-a-time loop on the 4KiB block
// hot path. Non-overlapping buffers assumed, dst==src is a no-op.
// Leaf; clobbers x1-x8 only.)
// ------------------------------------------------------------
.global memcpy
.type memcpy, @function
memcpy:
    mov x8, x0                       // saved dst (return value)
    cbz x2, 9f
    cmp x0, x1
    b.eq 9f
    mov x3, x0                       // dst cursor
1:  cmp x2, #32
    b.lo 2f
    ldp x4, x5, [x1], #16
    ldp x6, x7, [x1], #16
    stp x4, x5, [x3], #16
    stp x6, x7, [x3], #16
    sub x2, x2, #32
    b 1b
2:  cmp x2, #16
    b.lo 3f
    ldp x4, x5, [x1], #16
    stp x4, x5, [x3], #16
    sub x2, x2, #16
3:  tbz x2, #3, 4f                   // 8-byte tail?
    ldr x4, [x1], #8
    str x4, [x3], #8
    sub x2, x2, #8
4:  tbz x2, #2, 5f                   // 4-byte tail?
    ldr w4, [x1], #4
    str w4, [x3], #4
    sub x2, x2, #4
5:  tbz x2, #1, 6f                   // 2-byte tail?
    ldrh w4, [x1], #2
    strh w4, [x3], #2
    sub x2, x2, #2
6:  tbz x2, #0, 9f                   // 1-byte tail?
    ldrb w4, [x1], #1
    strb w4, [x3], #1
9:  mov x0, x8
    ret
.size memcpy, . - memcpy

// ------------------------------------------------------------
// memcmp(s1, s2, len) -> x0 (0=equal, !=0=different)
// ------------------------------------------------------------
.global memcmp
.type memcmp, @function
memcmp:
    cbz x2, 2f
1:
    ldrb w3, [x1], #1
    ldrb w4, [x0], #1
    cmp w3, w4
    b.ne 3f
    subs x2, x2, #1
    b.ne 1b
2:
    mov x0, #0
    ret
3:
    sub x0, x3, x4
    ret
.size memcmp, . - memcmp

// ------------------------------------------------------------
// afs_write_file(inode_num, offset, buffer, size) -> x0 (bytes written or <0 error)
//   Writes to a file using direct/indirect blocks, allocating new blocks as needed.
// ------------------------------------------------------------
.global afs_write_file
.type afs_write_file, @function
afs_write_file:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // inode_num
    mov x20, x1                      // offset
    mov x21, x2                      // buffer
    mov x22, x3                      // size

    // Check mounted
    adrp x23, g_fs_mounted
    add x23, x23, :lo12:g_fs_mounted
    ldr x24, [x23]
    cbz x24, write_file_not_mounted

    // Read inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x25, sp
    mov x0, x19
    mov x1, x25
    bl afs_read_inode
    cbnz x0, write_file_read_fail

    // Verify it's a regular file (not directory)
    ldrh w26, [x25, #0x1C]           // flags
    cmp w26, #IFLAG_REG
    b.ne write_file_not_reg

    // Calculate end position
    add x26, x20, x22                // offset + size
    ldr x27, [x25, #0x04]            // current file size
    cmp x26, x27
    csel x27, x26, x27, gt           // new_size = max(current, offset+size)

    // Calculate starting block and offset within block
    lsr x28, x20, #12                // offset / 4096
    and x29, x20, #0xFFF             // offset % 4096

    // Write data block by block. The src cursor is derived each iteration
    // as x21 + (x22 - x26) from callee-saved regs: holding it in x30 across
    // calls breaks, since x30 is the link register (LR after every bl).
    mov x26, x22                     // remaining bytes
write_file_loop:
    cbz x26, write_file_update_inode

    // Get or allocate block LBA for logical block x28.
    // afs_get_or_alloc_block returns LBA >= 0 on success, <0 on error.
    mov x0, x19
    mov x1, x28
    bl afs_get_or_alloc_block
    tbnz x0, #63, write_file_block_fail
    mov x27, x0                      // block LBA

    // Read block (for partial write at start/end; x27 is an FS-block index)
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, x27
    mov x1, sp
    bl afs_read_fs_block
    cmp x0, #8
    b.ne write_file_read_block_fail

    // Calculate how much to write in this block
    mov x0, #AINAFS_BLOCK_SIZE
    sub x0, x0, x29                  // space left in block from offset
    cmp x26, x0
    csel x0, x26, x0, lo             // bytes_this_block = min(remaining, space_left)

    // Copy data from src buffer to block buffer (sp) at offset x29
    mov x24, x0                      // save bytes_this_block
    add x0, sp, x29                  // dst = block buffer + offset
    sub x1, x22, x26                 // bytes written so far
    add x1, x21, x1                  // src = buffer + written
    mov x2, x24                      // len = bytes_this_block
    bl memcpy

    // Write block back
    mov x0, x27
    mov x1, sp
    bl afs_write_fs_block
    cmp x0, #8
    b.ne write_file_write_block_fail

    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, x24                      // bytes_this_block (mmc_write_block clobbered x0)
    sub x26, x26, x0                 // remaining bytes
    add x28, x28, #1                 // next logical block
    mov x29, #0                      // subsequent blocks start at offset 0
    b write_file_loop

write_file_update_inode:
    // Re-read the inode: block allocation updated the on-disk copy's
    // direct/indirect pointers, but our x25 copy is stale (writing it
    // back would zero the pointers we just allocated).
    mov x0, x19
    mov x1, x25
    bl afs_read_inode
    cbnz x0, write_file_inode_write_fail

    // Update inode size if grown. x27 held the last block LBA during the
    // loop, so recompute new_size = max(current, offset+size) here.
    add x27, x20, x22                // offset + size
    ldr x0, [x25, #0x04]             // current size
    cmp x27, x0
    b.le write_file_write_inode
    str x27, [x25, #0x04]            // new size

    // Update blocks count (approximate: size / block_size rounded up)
    add x0, x27, #AINAFS_BLOCK_SIZE - 1
    lsr x0, x0, #12
    str x0, [x25, #0x18]

write_file_write_inode:
    // Write inode back
    mov x0, x19
    mov x1, x25
    bl afs_write_inode
    cbnz x0, write_file_inode_write_fail

    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, x22                      // return bytes written
    b write_file_done

write_file_not_mounted:
    mov x0, #EINVAL
    b write_file_done
write_file_read_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b write_file_done
write_file_not_reg:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EISDIR
    b write_file_done
write_file_block_fail:
    add sp, sp, #AINAFS_INODE_SIZE   // inode buf only; no block buf held
    mov x0, #ENOSPC
    b write_file_done
write_file_read_block_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b write_file_done
write_file_write_block_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b write_file_done
write_file_inode_write_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b write_file_done

write_file_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_write_file, . - afs_write_file

// ------------------------------------------------------------
// afs_get_or_alloc_block(inode_num, logical_block) -> x0 (physical LBA or <0 error)
//   Like afs_get_block_lba but allocates new blocks for indirect pointers as needed.
// ------------------------------------------------------------
.global afs_get_or_alloc_block
.type afs_get_or_alloc_block, @function
afs_get_or_alloc_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                      // inode_num
    mov x20, x1                      // logical_block

    // Read inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x21, sp
    mov x0, x19
    mov x1, x21
    bl afs_read_inode
    cbnz x0, get_alloc_block_fail

    // Direct blocks (0-11)
    cmp x20, #AINAFS_DIRECT_BLOCKS
    b.hs get_alloc_indirect1

    // Compute direct block offset
    mov x22, #8
    mul x22, x20, x22
    add x22, x22, #0x20
    ldr x23, [x21, x22]
    cbz x23, get_alloc_direct_allocate
    mov x0, x23
    b get_alloc_done

get_alloc_direct_allocate:
    // Allocate new block
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_direct_fail
    mov x24, x0                      // save data block LBA
    str x0, [x21, x22]               // store in inode

    // Write inode back
    mov x0, x19
    mov x1, x21
    bl afs_write_inode
    cbnz x0, get_alloc_inode_fail

    mov x0, x24                      // block LBA (done releases inode buf)
    b get_alloc_done

get_alloc_indirect1:
    // Single indirect (12 - 12+512)
    sub x20, x20, #AINAFS_DIRECT_BLOCKS
    cmp x20, #AINAFS_INDIRECT_PER_BLOCK
    b.hs get_alloc_indirect2

    ldr x22, [x21, #0x80]            // indirect1
    cbz x22, get_alloc_indirect1_alloc

    // Read indirect block
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x22
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_alloc_read_fail
    mov x25, x22                       // ind block LBA (x22 becomes entry)
    ldr x22, [x23, x20, lsl #3]
    cbz x22, get_alloc_indirect1_entry_alloc
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, x22
    b get_alloc_done

get_alloc_indirect1_alloc:
    // Allocate indirect block
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_indirect1_fail
    str x0, [x21, #0x80]             // store in inode
    mov x22, x0

    // Write inode back
    mov x0, x19
    mov x1, x21
    bl afs_write_inode
    cbnz x0, get_alloc_inode_fail

    // Zero the new indirect block
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x23
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero

    // Allocate data block
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_data_fail
    mov x24, x0                      // save data block LBA
    str x0, [x23, x20, lsl #3]

    // Write indirect block
    mov x0, x22
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne get_alloc_write_fail

    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, x24                      // data block LBA (done releases inode)
    b get_alloc_done

get_alloc_indirect1_entry_alloc:
    // Allocate data block for this entry
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_data_fail
    mov x24, x0                      // save data block LBA
    str x0, [x23, x20, lsl #3]

    // Write indirect block back (to x25: x22 held the zero entry just
    // loaded, and writing this buffer to block 0 would clobber the
    // superblock while leaving the entry unlinked).
    mov x0, x25
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne get_alloc_write_fail

    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, x24                      // data block LBA (done releases inode)
    b get_alloc_done

get_alloc_indirect2:
    // Double indirect (#34). Entry invariant on entry here:
    //   x20 = logical - 524 (>= 512), x21 = inode buffer, x19 = inode_num.
    // Indices are re-derived from x20 before each use because
    // afs_alloc_block clobbers x23-x30 across calls.
    sub x20, x20, #AINAFS_INDIRECT_PER_BLOCK   // rel2 = logical - 524
    cmp x20, #(AINAFS_INDIRECT_PER_BLOCK * AINAFS_INDIRECT_PER_BLOCK)
    b.hs get_alloc_indirect3

    ldr x22, [x21, #0x88]            // indirect2 root block
    cbz x22, get_alloc_ind2_alloc_root

    // Read root (ind2) block into the shared buffer.
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x22
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_alloc_read_fail
    b get_alloc_ind2_ensure_sub

get_alloc_ind2_alloc_root:
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_direct_fail    // reuse ENOSPC label (no buf held)
    mov x22, x0
    str x0, [x21, #0x88]
    mov x0, x19
    mov x1, x21
    bl afs_write_inode
    cbnz x0, get_alloc_inode_fail

    // Zero the new root block and write it out.
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x23
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
    mov x0, x22
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne get_alloc_write_fail
    b get_alloc_ind2_ensure_sub          // buffer holds zeroed root

get_alloc_ind2_ensure_sub:
    // Buffer = root contents. sub = root[rel2 >> 9].
    lsr x27, x20, #9
    ldr x24, [x23, x27, lsl #3]
    cbz x24, get_alloc_ind2_alloc_sub

    // Read sub (ind1) block into the same buffer. Root LBA in x22 is
    // dead once we descend; reuse x22 for the sub LBA (x24 is about to
    // be overwritten with the data entry).
    mov x22, x24
    mov x0, x24
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_alloc_read_fail
    and x27, x20, #511
    ldr x24, [x23, x27, lsl #3]
    cbz x24, get_alloc_ind2_alloc_data_buf
    mov x0, x24
    add sp, sp, #AINAFS_BLOCK_SIZE
    b get_alloc_done

get_alloc_ind2_alloc_sub:
    // Buffer still holds root: link new sub block first.
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_data_fail    // buffer held
    mov x24, x0                          // sub block LBA
    lsr x27, x20, #9
    str x24, [x23, x27, lsl #3]
    mov x0, x22                          // root block LBA
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne get_alloc_write_fail

    // Zero buffer; sub LBA moves to x22 (root dead now).
    mov x22, x24
    mov x0, x23
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
    b get_alloc_ind2_alloc_data_buf

get_alloc_ind2_alloc_data_buf:
    // Buffer = sub (ind1) contents (or zeroed); entry rel2 & 511 is 0.
    // x22 = sub block LBA.
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_data_fail    // buffer held
    mov x27, x0                          // data block LBA (saved)
    and x28, x20, #511
    str x27, [x23, x28, lsl #3]
    mov x0, x22                          // sub block (ind1) LBA
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne get_alloc_write_fail
    mov x0, x27
    add sp, sp, #AINAFS_BLOCK_SIZE
    b get_alloc_done

get_alloc_indirect3:
    // Triple indirect write-allocation (#34) follows below via the
    // shared tail labels. rel3 = logical - 524 - 262144.
    sub x20, x20, #(AINAFS_INDIRECT_PER_BLOCK * AINAFS_INDIRECT_PER_BLOCK)

    ldr x22, [x21, #0x90]            // indirect3 root block
    cbz x22, get_alloc_ind3_alloc_root

    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x22
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_alloc_read_fail
    b get_alloc_ind3_ensure_mid

get_alloc_ind3_alloc_root:
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_direct_fail
    mov x22, x0
    str x0, [x21, #0x90]
    mov x0, x19
    mov x1, x21
    bl afs_write_inode
    cbnz x0, get_alloc_inode_fail
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x23
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
    mov x0, x22
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne get_alloc_write_fail
    b get_alloc_ind3_ensure_mid          // buffer holds zeroed root

get_alloc_ind3_ensure_mid:
    // Buffer = ind3 root. mid = root[rel3 >> 18].
    lsr x27, x20, #18
    ldr x24, [x23, x27, lsl #3]
    cbz x24, get_alloc_ind3_alloc_mid

    // Read mid (ind2) block.
    mov x0, x24
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_alloc_read_fail
    b get_alloc_ind3_ensure_sub

get_alloc_ind3_alloc_mid:
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_data_fail
    mov x24, x0                          // mid block LBA
    lsr x27, x20, #18
    str x24, [x23, x27, lsl #3]
    mov x0, x22                          // root block LBA
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne get_alloc_write_fail
    mov x0, x23
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
    // Re-establish root LBA in x22 (untouched), descend with zeroed mid.
    b get_alloc_ind3_ensure_sub

get_alloc_ind3_ensure_sub:
    // Buffer = mid (ind2) contents. sub = mid[(rel3 >> 9) & 511].
    // Mid LBA (x24 on both entry paths) is stashed in the inode's
    // reserved padding at [x21, #0xA0]: it must survive afs_alloc_block,
    // which clobbers x23-x30, and x19-x22 carry inode_num/rel/buf/root.
    str x24, [x21, #0xA0]
    lsr x27, x20, #9
    and x27, x27, #511
    ldr x24, [x23, x27, lsl #3]
    cbz x24, get_alloc_ind3_alloc_sub

    // Root LBA in x22 is dead once we descend; reuse it for sub LBA.
    mov x22, x24
    mov x0, x24
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne get_alloc_read_fail
    and x27, x20, #511
    ldr x24, [x23, x27, lsl #3]
    cbz x24, get_alloc_ind3_alloc_data_buf
    mov x0, x24
    add sp, sp, #AINAFS_BLOCK_SIZE
    b get_alloc_done

get_alloc_ind3_alloc_sub:
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_data_fail
    mov x24, x0                          // sub block LBA
    lsr x27, x20, #9
    and x27, x27, #511
    str x24, [x23, x27, lsl #3]
    ldr x0, [x21, #0xA0]                 // mid block LBA
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne get_alloc_write_fail
    mov x22, x24                         // sub LBA for the data tail
    mov x0, x23
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
    b get_alloc_ind3_alloc_data_buf

get_alloc_ind3_alloc_data_buf:
    // Buffer = sub contents (or zeroed); entry rel3 & 511 is 0.
    // x22 = sub block LBA.
    bl afs_alloc_block
    tbnz x0, #63, get_alloc_data_fail
    mov x27, x0
    and x28, x20, #511
    str x27, [x23, x28, lsl #3]
    mov x0, x22                          // sub block LBA
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne get_alloc_write_fail
    mov x0, x27
    add sp, sp, #AINAFS_BLOCK_SIZE
    b get_alloc_done

get_alloc_block_fail:
    mov x0, #EIO
    b get_alloc_done

get_alloc_direct_fail:
    mov x0, #ENOSPC
    b get_alloc_done

get_alloc_inode_fail:
    mov x0, #EIO
    b get_alloc_done

get_alloc_indirect1_fail:
    mov x0, #ENOSPC
    b get_alloc_done

get_alloc_data_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #ENOSPC
    b get_alloc_done

get_alloc_write_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b get_alloc_done

get_alloc_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
    b get_alloc_done

get_alloc_done:
    add sp, sp, #AINAFS_INODE_SIZE
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_get_or_alloc_block, . - afs_get_or_alloc_block

// ------------------------------------------------------------
// afs_unlink(dir_inode, name, name_len) -> x0 (0=ok, <0=error)
//   Removes a directory entry and decrements link count.
//   If link count reaches 0, frees inode and its blocks.
// ------------------------------------------------------------
.global afs_unlink
.type afs_unlink, @function
afs_unlink:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                      // dir_inode (parent)
    mov x20, x1                      // name
    mov x21, x2                      // name_len

    // Check mounted
    adrp x22, g_fs_mounted
    add x22, x22, :lo12:g_fs_mounted
    ldr x23, [x22]
    cbz x23, unlink_not_mounted

    // Check name_len valid
    cbz x21, unlink_invalid_name
    cmp x21, #255
    b.hi unlink_invalid_name

    // Read parent inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x24, sp
    mov x0, x19
    mov x1, x24
    bl afs_read_inode
    cbnz x0, unlink_parent_read_fail

    // Verify parent is a directory
    ldrh w25, [x24, #0x1C]
    cmp w25, #IFLAG_DIR
    b.ne unlink_not_dir

    // Lookup the entry to get child inode
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl afs_lookup
    cmp x0, #0
    blt unlink_not_found
    mov x25, x0                      // child_inode

    // Read child inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x26, sp
    mov x0, x25
    mov x1, x26
    bl afs_read_inode
    cbnz x0, unlink_child_read_fail

    // Decrement link count
    ldr w27, [x26, #0x14]            // links
    subs w27, w27, #1
    str w27, [x26, #0x14]

    // If link count reaches 0, free inode and blocks
    cbz w27, unlink_free_inode

    // Otherwise just write child inode back
    mov x0, x25
    mov x1, x26
    bl afs_write_inode
    cbnz x0, unlink_child_write_fail
    b unlink_remove_entry

unlink_free_inode:
    // Free all blocks in the inode
    mov x0, x25
    bl afs_free_inode_blocks
    cbnz x0, unlink_free_blocks_fail

    // Clear inode (mode = 0)
    mov x0, x26
    mov x1, #AINAFS_INODE_SIZE
    bl memzero

    // Write cleared inode
    mov x0, x25
    mov x1, x26
    bl afs_write_inode
    cbnz x0, unlink_child_write_fail

unlink_remove_entry:
    // Remove directory entry from parent (set inode to 0)
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl afs_remove_dir_entry
    cbnz x0, unlink_remove_fail

    // Update parent inode size (decrease by entry size)
    // For simplicity, we don't compact the directory here
    // Just write parent inode back
    mov x0, x19
    mov x1, x24
    bl afs_write_inode
    cbnz x0, unlink_parent_write_fail

    add sp, sp, #AINAFS_INODE_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #0
    b unlink_done

unlink_not_mounted:
    mov x0, #EINVAL
    b unlink_done
unlink_invalid_name:
    mov x0, #EINVAL
    b unlink_done
// Exit-path stack discipline: the parent inode buffer (x24) is held from
// the parent read onward; the child inode buffer (x26) joins it at the
// child read. Each label below releases exactly what is held at that point
// (previously several released only one buffer, corrupting the restore).
unlink_parent_read_fail:
    add sp, sp, #AINAFS_INODE_SIZE   // parent buffer
    mov x0, #EIO
    b unlink_done
unlink_not_dir:
    add sp, sp, #AINAFS_INODE_SIZE   // parent buffer
    mov x0, #ENOTDIR
    b unlink_done
unlink_not_found:
    add sp, sp, #AINAFS_INODE_SIZE   // parent buffer (child not yet alloc'd)
    mov x0, #ENOENT
    b unlink_done
unlink_child_read_fail:
    add sp, sp, #AINAFS_INODE_SIZE   // child buffer
    add sp, sp, #AINAFS_INODE_SIZE   // parent buffer
    mov x0, #EIO
    b unlink_done
unlink_child_write_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b unlink_done
unlink_free_blocks_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b unlink_done
unlink_remove_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b unlink_done
unlink_parent_write_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b unlink_done

unlink_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_unlink, . - afs_unlink

// ------------------------------------------------------------
// afs_remove_dir_entry(parent_inode, name, name_len) -> x0 (0=ok, <0=error)
//   Finds and clears a directory entry (sets inode to 0).
// ------------------------------------------------------------
.global afs_remove_dir_entry
.type afs_remove_dir_entry, @function
afs_remove_dir_entry:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // parent_inode
    mov x20, x1                      // name
    mov x21, x2                      // name_len

    // Check mounted
    adrp x22, g_fs_mounted
    add x22, x22, :lo12:g_fs_mounted
    ldr x23, [x22]
    cbz x23, remove_dir_not_mounted

    // Read parent inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x24, sp
    mov x0, x19
    mov x1, x24
    bl afs_read_inode
    cbnz x0, remove_dir_parent_read_fail

    // Iterate through direct blocks
    mov x25, #0
remove_dir_loop:
    cmp x25, #AINAFS_DIRECT_BLOCKS
    b.hs remove_dir_not_found

    // Compute direct block offset
    mov x26, #8
    mul x26, x25, x26
    add x26, x26, #0x20
    ldr x26, [x24, x26]
    cbz x26, remove_dir_advance_block   // empty slot: no buffer held

    // Read directory block
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x27, sp
    mov x0, x26
    mov x1, x27
    bl afs_read_fs_block
    cmp x0, #8
    b.ne remove_dir_read_fail

    // Scan for matching entry
    mov x28, x27                     // buffer
    mov x29, #0                      // offset
remove_dir_scan:
    cmp x29, #AINAFS_BLOCK_SIZE
    b.hs remove_dir_next_block

    ldr x30, [x28, x29]              // inode number
    cbz x30, remove_dir_next_entry   // empty slot, skip

    // Check name_len
    add x0, x28, x29
    add x0, x0, #8
    ldrb w0, [x0]
    cbz w0, remove_dir_next_entry

    cmp w0, w21
    b.ne remove_dir_next_entry

    // Compare name
    add x0, x28, x29
    add x0, x0, #12
    mov x1, x20
    mov x2, x21
    bl memcmp
    cbz x0, remove_dir_found

remove_dir_next_entry:
    // Skip to next entry
    add x0, x28, x29
    add x0, x0, #8
    ldrb w0, [x0]
    uxtw x0, w0
    add x0, x0, #12
    add x0, x0, #3
    and x0, x0, #-4
    add x29, x29, x0
    b remove_dir_scan

remove_dir_found:
    // Found it - clear the inode (set to 0)
    str xzr, [x28, x29]

    // Write block back
    mov x0, x26
    mov x1, x27
    bl afs_write_fs_block
    cmp x0, #8
    b.ne remove_dir_write_fail

    add sp, sp, #AINAFS_BLOCK_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #0
    b remove_dir_done

remove_dir_next_block:
    add sp, sp, #AINAFS_BLOCK_SIZE   // release this block's buffer
remove_dir_advance_block:
    add x25, x25, #1
    b remove_dir_loop

remove_dir_not_found:
    add sp, sp, #AINAFS_INODE_SIZE   // parent inode buffer still held
    mov x0, #ENOENT
    b remove_dir_done
remove_dir_parent_read_fail:
    add sp, sp, #AINAFS_INODE_SIZE   // parent inode buffer only
    mov x0, #EIO
    b remove_dir_done
remove_dir_not_mounted:
    mov x0, #EINVAL
    b remove_dir_done
remove_dir_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b remove_dir_done
remove_dir_write_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b remove_dir_done

remove_dir_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_remove_dir_entry, . - afs_remove_dir_entry

// ------------------------------------------------------------
// afs_free_inode_blocks(inode_num) -> x0 (0=ok, <0=error)
//   Frees all blocks referenced by an inode (direct + indirect).
// ------------------------------------------------------------
.global afs_free_inode_blocks
.type afs_free_inode_blocks, @function
afs_free_inode_blocks:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // inode_num

    // Read inode
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x20, sp
    mov x0, x19
    mov x1, x20
    bl afs_read_inode
    cbnz x0, free_blocks_fail

    // Free direct blocks
    mov x21, #0
free_direct_loop:
    cmp x21, #AINAFS_DIRECT_BLOCKS
    b.hs free_indirect1

    mov x22, #8
    mul x22, x21, x22
    add x22, x22, #0x20
    ldr x23, [x20, x22]
    cbz x23, free_direct_next
    mov x0, x23
    bl afs_free_block
    // Ignore errors for now
free_direct_next:
    add x21, x21, #1
    b free_direct_loop

free_indirect1:
    // Free single indirect block
    ldr x21, [x20, #0x80]
    cbz x21, free_indirect2

    // Read indirect block
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x22, sp
    mov x0, x21
    mov x1, x22
    bl afs_read_fs_block
    cmp x0, #8
    b.ne free_indirect1_read_fail

    // Free all referenced blocks. The index lives in x19 (preserved by
    // afs_free_block, which saves x19-x22 but clobbers x23+; inode_num in
    // x19 is dead after the read above). x22 (buffer) is likewise preserved.
    mov x19, #0
free_indirect1_loop:
    cmp x19, #AINAFS_INDIRECT_PER_BLOCK
    b.hs free_indirect1_done
    ldr x24, [x22, x19, lsl #3]
    cbz x24, free_indirect1_next
    mov x0, x24
    bl afs_free_block
free_indirect1_next:
    add x19, x19, #1
    b free_indirect1_loop

free_indirect1_done:
    add sp, sp, #AINAFS_BLOCK_SIZE
    // Free the indirect block itself
    mov x0, x21
    bl afs_free_block

free_indirect2:
    // Double indirect tree (#34): root in scratch+0, subs in scratch+4096.
    // Loop state lives in x19 (i2), x21 (sub), x22 (i1): all preserved by
    // afs_free_block (saves x19-x22) and afs_read_fs_block (saves x19,x20).
    // Buffer pointers are re-derived from scratch each iteration because
    // afs_free_block clobbers x23+.
    ldr x21, [x20, #0x88]
    cbz x21, free_indirect3

    adrp x23, g_afs_ind_scratch
    add x23, x23, :lo12:g_afs_ind_scratch
    mov x0, x21
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne free_indirect3              // best effort: unreadable root, move on

    mov x19, #0                      // i2
free_ind2_loop:
    cmp x19, #AINAFS_INDIRECT_PER_BLOCK
    b.hs free_ind2_root_done
    adrp x23, g_afs_ind_scratch
    add x23, x23, :lo12:g_afs_ind_scratch
    ldr x21, [x23, x19, lsl #3]      // sub (ind1) block LBA
    cbz x21, free_ind2_next
    add x23, x23, #AINAFS_BLOCK_SIZE // sub buffer
    mov x0, x21
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne free_ind2_next
    mov x22, #0                      // i1
free_ind2_inner:
    cmp x22, #AINAFS_INDIRECT_PER_BLOCK
    b.hs free_ind2_sub_done
    adrp x23, g_afs_ind_scratch
    add x23, x23, :lo12:g_afs_ind_scratch
    add x23, x23, #AINAFS_BLOCK_SIZE
    ldr x24, [x23, x22, lsl #3]
    cbz x24, free_ind2_inner_next
    mov x0, x24
    bl afs_free_block
free_ind2_inner_next:
    add x22, x22, #1
    b free_ind2_inner
free_ind2_sub_done:
    mov x0, x21                      // free the sub block itself
    bl afs_free_block
free_ind2_next:
    add x19, x19, #1
    b free_ind2_loop
free_ind2_root_done:
    ldr x0, [x20, #0x88]             // free the ind2 root
    bl afs_free_block
    b free_indirect3

free_indirect3:
    // Triple indirect tree (#34): root scratch+0, mid +4096, sub +8192.
    // i3 in x19, i2 in x22 (both survive afs_free_block), i1 and the mid
    // LBA in stack slots [sp+0], [sp+8] (sub sp released at free_ind3_out).
    ldr x21, [x20, #0x90]
    cbz x21, free_blocks_done

    sub sp, sp, #32
    adrp x23, g_afs_ind_scratch
    add x23, x23, :lo12:g_afs_ind_scratch
    mov x0, x21
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne free_ind3_out

    mov x19, #0                      // i3
free_ind3_loop:
    cmp x19, #AINAFS_INDIRECT_PER_BLOCK
    b.hs free_ind3_root_done
    adrp x23, g_afs_ind_scratch
    add x23, x23, :lo12:g_afs_ind_scratch
    ldr x21, [x23, x19, lsl #3]      // mid (ind2) block LBA
    cbz x21, free_ind3_next
    str x21, [sp, #0]                // mid LBA (rides across calls)
    add x23, x23, #AINAFS_BLOCK_SIZE
    mov x0, x21
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne free_ind3_next
    mov x22, #0                      // i2
free_ind3_mid_loop:
    cmp x22, #AINAFS_INDIRECT_PER_BLOCK
    b.hs free_ind3_mid_done
    adrp x23, g_afs_ind_scratch
    add x23, x23, :lo12:g_afs_ind_scratch
    add x23, x23, #AINAFS_BLOCK_SIZE
    ldr x21, [x23, x22, lsl #3]      // sub (ind1) block LBA
    cbz x21, free_ind3_mid_next
    str x21, [sp, #8]                // sub LBA
    add x23, x23, #AINAFS_BLOCK_SIZE
    mov x0, x21
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne free_ind3_mid_next
    mov x24, #0
    str x24, [sp, #16]               // i1 = 0
free_ind3_inner:
    ldr x24, [sp, #16]
    cmp x24, #AINAFS_INDIRECT_PER_BLOCK
    b.hs free_ind3_sub_done
    adrp x23, g_afs_ind_scratch
    add x23, x23, :lo12:g_afs_ind_scratch
    add x0, x23, #8192
    ldr x24, [sp, #16]
    ldr x25, [x0, x24, lsl #3]
    cbz x25, free_ind3_inner_next
    mov x0, x25
    bl afs_free_block
free_ind3_inner_next:
    ldr x24, [sp, #16]
    add x24, x24, #1
    str x24, [sp, #16]
    b free_ind3_inner
free_ind3_sub_done:
    ldr x0, [sp, #8]                 // free sub block
    bl afs_free_block
free_ind3_mid_next:
    add x22, x22, #1
    b free_ind3_mid_loop
free_ind3_mid_done:
    ldr x0, [sp, #0]                 // free mid block
    bl afs_free_block
free_ind3_next:
    add x19, x19, #1
    b free_ind3_loop
free_ind3_root_done:
    ldr x0, [x20, #0x90]             // free the ind3 root
    bl afs_free_block
free_ind3_out:
    add sp, sp, #32
    b free_blocks_done

free_indirect1_read_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    b free_blocks_done

free_blocks_fail:
    mov x0, #EIO
    b free_blocks_done

free_blocks_done:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #0
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_free_inode_blocks, . - afs_free_inode_blocks

// ------------------------------------------------------------
// afs_rename(old_dir, old_name, old_len, new_dir, new_name, new_len) -> x0 (0=ok, <0=error)
//   Renames/moves a file or directory.
// ------------------------------------------------------------
.global afs_rename
.type afs_rename, @function
afs_rename:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                      // old_dir
    mov x20, x1                      // old_name
    mov x21, x2                      // old_len
    mov x22, x3                      // new_dir
    mov x23, x4                      // new_name
    mov x24, x5                      // new_len

    // Check mounted
    adrp x25, g_fs_mounted
    add x25, x25, :lo12:g_fs_mounted
    ldr x26, [x25]
    cbz x26, rename_not_mounted

    // Check name lengths
    cbz x21, rename_invalid_name
    cbz x24, rename_invalid_name
    cmp x21, #255
    b.hi rename_invalid_name
    cmp x24, #255
    b.hi rename_invalid_name

    // Lookup old entry
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl afs_lookup
    cmp x0, #0
    blt rename_not_found
    mov x25, x0                      // inode_num

    // Check if new name already exists in new_dir
    mov x0, x22
    mov x1, x23
    mov x2, x24
    bl afs_lookup
    cmp x0, #0
    b.ge rename_exists

    // Add new directory entry in new_dir
    mov x0, x22
    mov x1, x23
    mov x2, x24
    mov x3, x25
    bl afs_add_dir_entry
    cbnz x0, rename_add_fail

    // Remove old directory entry from old_dir
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl afs_remove_dir_entry
    cbnz x0, rename_remove_fail

    // Cross-directory or same-directory: the entry moved, so the link
    // count is unchanged (afs_add_dir_entry/afs_remove_dir_entry do not
    // adjust it). The previous code incremented links on cross-directory
    // renames, leaking a reference that a later unlink could never free.
rename_same_dir:
    // For same directory, it's just a rename - update parent inode
    mov x0, x19
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x25, sp
    mov x1, x25
    bl afs_read_inode
    cbnz x0, rename_parent_fail
    // Update mtime would be good here
    mov x0, x19
    mov x1, x25
    bl afs_write_inode
    cbnz x0, rename_parent_fail
    add sp, sp, #AINAFS_INODE_SIZE

    mov x0, #0
    b rename_done

rename_not_mounted:
    mov x0, #EINVAL
    b rename_done
rename_invalid_name:
    mov x0, #EINVAL
    b rename_done
rename_not_found:
    mov x0, #ENOENT
    b rename_done
rename_exists:
    mov x0, #EEXIST
    b rename_done
rename_add_fail:
    mov x0, #EIO
    b rename_done
rename_remove_fail:
    mov x0, #EIO
    b rename_done
rename_parent_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b rename_done

rename_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_rename, . - afs_rename

// ------------------------------------------------------------
// afs_crc32(crc, data, len) -> x0 (updated crc)
//   CRC-32/ISO-HDLC (polynomial 0xEDB88320, reflected).
//   Initial value should be 0xFFFFFFFF, final xor 0xFFFFFFFF.
// ------------------------------------------------------------
.global afs_crc32
.type afs_crc32, @function
afs_crc32:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                      // crc
    mov x20, x1                      // data
    mov x21, x2                      // len

    // Polynomial 0xEDB88320 (reflected)
    mov w22, #0x8320
    movk w22, #0xEDB8, lsl #16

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

    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_crc32, . - afs_crc32

.section .rodata
msg_mount:
    .asciz "AFS: mounted at LBA "
msg_mounted:
    .asciz "AFS: mounted OK\r\n"
msg_magic_fail:
    .asciz "AFS: bad magic\r\n"

// ------------------------------------------------------------
// AINA-FS write-path self-test (#34, AFS_SELFTEST builds only).
// Mounts the RAM-stub image (loaded by the harness at 0x46000000,
// g_mmc_stub_base already set by boot/start.S), creates a file and
// exercises direct + ind1 + ind2 write allocation, read-back, an
// unlink tree free, and reuse of the freed blocks. Inode number is
// kept in x19 across calls (preserved by every callee used here).
// ------------------------------------------------------------
#ifdef AFS_SELFTEST

    .section .bss
    .align 8
afs_st_wbuf:
    .skip 8192
afs_st_rbuf:
    .skip 4096
afs_st_case:
    .zero 8

    .section .rodata
afs_st_s_mount:    .asciz "AFS-SELFTEST: case0 mount "
afs_st_s_create:   .asciz "AFS-SELFTEST: case1 create "
afs_st_s_wdirect:  .asciz "AFS-SELFTEST: case2 write-direct "
afs_st_s_wind1:    .asciz "AFS-SELFTEST: case3 write-ind1 "
afs_st_s_wind2:    .asciz "AFS-SELFTEST: case4 write-ind2 "
afs_st_s_over:     .asciz "AFS-SELFTEST: case5 overwrite-head "
afs_st_s_rdirect:  .asciz "AFS-SELFTEST: case6 read-direct "
afs_st_s_rind1:    .asciz "AFS-SELFTEST: case7 read-ind1 "
afs_st_s_rind2:    .asciz "AFS-SELFTEST: case8 read-ind2 "
afs_st_s_unlink:   .asciz "AFS-SELFTEST: case9 unlink "
afs_st_s_reuse:    .asciz "AFS-SELFTEST: case10 reuse-ind2 "
afs_st_s_okline:   .asciz "ok\r\n"
afs_st_s_failline: .asciz "FAIL\r\n"
afs_st_s_pass:     .asciz "AFS-SELFTEST: PASS\r\n"
afs_st_s_fail:     .asciz "AFS-SELFTEST: FAIL\r\n"
afs_st_name_big:   .asciz "big.bin"
afs_st_name_r2:    .asciz "r2.bin"

    .section .text
    .align 4

// afs_st_set_case(adr x0 = string): store current case label.
    .type afs_st_set_case, @function
afs_st_set_case:
    adrp x1, afs_st_case
    add x1, x1, :lo12:afs_st_case
    str x0, [x1]
    ret
.size afs_st_set_case, . - afs_st_set_case

// afs_st_case_ok(): print "<case>ok\r\n". Preserves x19-x28 (uart_puts
// only clobbers x0-x5 and saves x19 itself).
    .type afs_st_case_ok, @function
afs_st_case_ok:
    stp x29, x30, [sp, #-16]!
    adrp x0, afs_st_case
    add x0, x0, :lo12:afs_st_case
    ldr x0, [x0]
    bl uart_puts
    adr x0, afs_st_s_okline
    bl uart_puts
    ldp x29, x30, [sp], #16
    ret
.size afs_st_case_ok, . - afs_st_case_ok

// afs_st_fail(): print "<case>FAIL\r\n" + summary, then exit epilogue.
// Reached by branch (not bl); never returns.
    .type afs_st_fail, @function
afs_st_fail:
    adrp x0, afs_st_case
    add x0, x0, :lo12:afs_st_case
    ldr x0, [x0]
    bl uart_puts
    adr x0, afs_st_s_failline
    bl uart_puts
    adr x0, afs_st_s_fail
    bl uart_puts
    b afs_st_done
.size afs_st_fail, . - afs_st_fail

// afs_st_fill(buf=x0, len=x1, byte=w2): fill with a constant byte.
    .type afs_st_fill, @function
afs_st_fill:
    cbz x1, 2f
1:
    strb w2, [x0], #1
    subs x1, x1, #1
    b.ne 1b
2:
    ret
.size afs_st_fill, . - afs_st_fill

// afs_st_check(buf=x0, len=x1, byte=w2) -> x0 = 0 ok, 1 mismatch.
    .type afs_st_check, @function
afs_st_check:
    cbz x1, 3f
1:
    ldrb w3, [x0], #1
    cmp w3, w2
    b.ne 2f
    subs x1, x1, #1
    b.ne 1b
3:
    mov x0, #0
    ret
2:
    mov x0, #1
    ret
.size afs_st_check, . - afs_st_check

// afs_st_wbuf_addr() -> x0 = wbuf; afs_st_rbuf_addr() -> x0 = rbuf.
    .type afs_st_wbuf_addr, @function
afs_st_wbuf_addr:
    adrp x0, afs_st_wbuf
    add x0, x0, :lo12:afs_st_wbuf
    ret
.size afs_st_wbuf_addr, . - afs_st_wbuf_addr

    .type afs_st_rbuf_addr, @function
afs_st_rbuf_addr:
    adrp x0, afs_st_rbuf
    add x0, x0, :lo12:afs_st_rbuf
    ret
.size afs_st_rbuf_addr, . - afs_st_rbuf_addr

.global afs_write_selftest
.type afs_write_selftest, @function
afs_write_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    // case0: mount the RAM image (2048 FS blocks = 16384 sectors).
    adr x0, afs_st_s_mount
    bl afs_st_set_case
    mov x0, #0
    movz x1, #16384
    bl afs_mount
    cbnz x0, afs_st_fail
    bl afs_st_case_ok

    // case1: create big.bin in root (root inode 2, IFREG|0644).
    adr x0, afs_st_s_create
    bl afs_st_set_case
    mov x0, #2
    adr x1, afs_st_name_big
    mov x2, #7
    movz x3, #0x81A4
    bl afs_create
    tbnz x0, #63, afs_st_fail
    mov x19, x0                      // inode number, kept in x19
    bl afs_st_case_ok

    // case2: write-direct: 8192 bytes of 0xA5 at offset 0.
    adr x0, afs_st_s_wdirect
    bl afs_st_set_case
    bl afs_st_wbuf_addr
    movz x1, #8192
    mov w2, #0xA5
    bl afs_st_fill
    bl afs_st_wbuf_addr
    mov x2, x0
    mov x0, x19
    mov x1, #0
    movz x3, #8192
    bl afs_write_file
    movz x4, #8192
    cmp x0, x4
    b.ne afs_st_fail
    bl afs_st_case_ok

    // case3: write-ind1: 8192 bytes of 0x5A at block 12 (offset 49152).
    adr x0, afs_st_s_wind1
    bl afs_st_set_case
    bl afs_st_wbuf_addr
    movz x1, #8192
    mov w2, #0x5A
    bl afs_st_fill
    bl afs_st_wbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #49152
    movz x3, #8192
    bl afs_write_file
    movz x4, #8192
    cmp x0, x4
    b.ne afs_st_fail
    bl afs_st_case_ok

    // case4: write-ind2: 8192 bytes of 0xC3 at block 524 (offset 2146304).
    adr x0, afs_st_s_wind2
    bl afs_st_set_case
    bl afs_st_wbuf_addr
    movz x1, #8192
    mov w2, #0xC3
    bl afs_st_fill
    bl afs_st_wbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #0x20C
    lsl x1, x1, #12                    // 2146304
    movz x3, #8192
    bl afs_write_file
    movz x4, #8192
    cmp x0, x4
    b.ne afs_st_fail
    bl afs_st_case_ok

    // case5: overwrite-head: 5000 bytes of 0x3C at offset 0.
    adr x0, afs_st_s_over
    bl afs_st_set_case
    bl afs_st_wbuf_addr
    movz x1, #8192
    mov w2, #0x3C
    bl afs_st_fill
    bl afs_st_wbuf_addr
    mov x2, x0
    mov x0, x19
    mov x1, #0
    movz x3, #5000
    bl afs_write_file
    movz x4, #5000
    cmp x0, x4
    b.ne afs_st_fail
    bl afs_st_case_ok

    // case6: read-direct: block0 all 0x3C; block1 = 904x0x3C + 0xA5 rest.
    adr x0, afs_st_s_rdirect
    bl afs_st_set_case
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    mov x1, #0
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0x3C
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    mov x1, #4096
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #904
    mov w2, #0x3C
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_rbuf_addr
    add x0, x0, #904
    movz x1, #3192
    mov w2, #0xA5
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_case_ok

    // case7: read-ind1: blocks 12 and 13 all 0x5A.
    adr x0, afs_st_s_rind1
    bl afs_st_set_case
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #49152
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0x5A
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #53248
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0x5A
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_case_ok

    // case8: read-ind2: blocks 524 and 525 all 0xC3.
    adr x0, afs_st_s_rind2
    bl afs_st_set_case
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #0x20C
    lsl x1, x1, #12
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0xC3
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #0x20D
    lsl x1, x1, #12                    // 2150400
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0xC3
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_case_ok

    // case9: unlink big.bin; lookup must then report ENOENT.
    adr x0, afs_st_s_unlink
    bl afs_st_set_case
    mov x0, #2
    adr x1, afs_st_name_big
    mov x2, #7
    bl afs_unlink
    cbnz x0, afs_st_fail
    mov x0, #2
    adr x1, afs_st_name_big
    mov x2, #7
    bl afs_lookup
    tbnz x0, #63, afs_st_case9_ok
    b afs_st_fail
afs_st_case9_ok:
    bl afs_st_case_ok

    // case10: reuse freed blocks: r2.bin, ind2 block = 0x77 fill.
    adr x0, afs_st_s_reuse
    bl afs_st_set_case
    mov x0, #2
    adr x1, afs_st_name_r2
    mov x2, #6
    movz x3, #0x81A4
    bl afs_create
    tbnz x0, #63, afs_st_fail
    mov x19, x0
    bl afs_st_wbuf_addr
    mov x1, #4096
    mov w2, #0x77
    bl afs_st_fill
    bl afs_st_wbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #0x20C
    lsl x1, x1, #12
    mov x3, #4096
    bl afs_write_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #0x20C
    lsl x1, x1, #12
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0x77
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_case_ok

    adr x0, afs_st_s_pass
    bl uart_puts

afs_st_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_write_selftest, . - afs_write_selftest

#endif // AFS_SELFTEST