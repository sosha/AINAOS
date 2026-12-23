// fs/ainafs/ainafs.S — AINA-FS core implementation + swap file support.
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
// Swap file:
//   Path: /swap/pagefile.swp
//   Created via afs_create_file, read/written via afs_read_file / afs_write_file
//   and exposed to demand paging via afs_swap_init / afs_swap_read_page / afs_swap_write_page.

.equ AINAFS_MAGIC,              0x41494E41
.equ AINAFS_VERSION,            1
.equ AINAFS_BLOCK_SIZE,         4096
.equ AINAFS_INODE_SIZE,         256
.equ AINAFS_INODES_PER_BLOCK,   16
.equ AINAFS_DIRECT_BLOCKS,      12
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

// Swap file defaults
.equ SWAP_DEFAULT_PAGES,  4096                  // 16 MiB swapfile (4096 * 4 KiB)
.equ SWAP_DEFAULT_BYTES,  (SWAP_DEFAULT_PAGES * AINAFS_BLOCK_SIZE)
.equ SWAP_MODE_REG,       (IFREG | 0600)
.equ SWAP_MODE_DIR,       (IFDIR | 0700)

// Error codes
.equ ENOENT,  -2
.equ EIO,     -5
.equ ENOSPC,  -28
.equ EEXIST,  -17
.equ ENOTDIR, -20
.equ EISDIR,  -21
.equ EINVAL,  -22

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

// Swap file state
.global g_swap_inode
g_swap_inode:
    .zero 8

.global g_swap_size
g_swap_size:
    .zero 8

.global g_swap_ready
g_swap_ready:
    .zero 8

.section .rodata
.align 4
swap_dir_name:
    .asciz "swap"
swap_file_name:
    .asciz "pagefile.swp"
swap_full_path:
    .asciz "/swap/pagefile.swp"

.section .text
.align 4

// ------------------------------------------------------------
// afs_read_fs_block(fsblk=x0, dst=x1) -> x0 (8 sectors or <0 error)
// afs_write_fs_block(fsblk=x0, src=x1) -> x0 (8 sectors or <0 error)
// ------------------------------------------------------------
.global afs_read_fs_block
.type afs_read_fs_block, @function
afs_read_fs_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0
    mov x20, x1

    adrp x0, g_fs_superblock_lba
    add x0, x0, :lo12:g_fs_superblock_lba
    ldr x0, [x0]
    lsl x1, x19, #3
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

    mov x19, x0
    mov x20, x1

    adrp x0, g_fs_superblock_lba
    add x0, x0, :lo12:g_fs_superblock_lba
    ldr x0, [x0]
    lsl x1, x19, #3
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
// ------------------------------------------------------------
.global afs_mount
.type afs_mount, @function
afs_mount:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0
    mov x20, x1

    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x21, sp

    mov x0, x19
    mov x1, x21
    mov x2, #8
    bl mmc_read_block
    cmp x0, #8
    b.ne mount_read_fail

    ldr w22, [x21, #0x000]
    mov w23, #0x4E41
    movk w23, #0x4149, lsl #16
    cmp w22, w23
    b.ne mount_magic_fail

    ldr w22, [x21, #0x004]
    cmp w22, #AINAFS_VERSION
    b.ne mount_version_fail

    ldr w22, [x21, #0x008]
    cmp w22, #AINAFS_BLOCK_SIZE
    b.ne mount_blocksize_fail

    mov x0, #0xFFFFFFFF
    mov x1, x21
    mov x2, #0x3C
    bl afs_crc32
    mvn w0, w0
    ldr w22, [x21, #0x03C]
    cmp w0, w22
    b.ne mount_crc_fail

    ldr x22, [x21, #0x010]
    ldr x23, [x21, #0x018]
    ldr w24, [x21, #0x020]
    ldr x25, [x21, #0x028]
    ldr w26, [x21, #0x030]
    ldr x27, [x21, #0x034]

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

    // Reset swap state on mount
    adrp x0, g_swap_ready
    add x0, x0, :lo12:g_swap_ready
    str xzr, [x0]
    adrp x0, g_swap_inode
    add x0, x0, :lo12:g_swap_inode
    str xzr, [x0]
    adrp x0, g_swap_size
    add x0, x0, :lo12:g_swap_size
    str xzr, [x0]

    mov x0, #0
    b mount_done

mount_read_fail:
    mov x0, #EIO
    b mount_done
mount_magic_fail:
mount_version_fail:
mount_blocksize_fail:
mount_crc_fail:
    mov x0, #EINVAL

mount_done:
    add sp, sp, #AINAFS_BLOCK_SIZE
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_mount, . - afs_mount

// ------------------------------------------------------------
// afs_read_inode(inode_num, buffer) -> x0 (0=ok, <0=error)
// ------------------------------------------------------------
.global afs_read_inode
.type afs_read_inode, @function
afs_read_inode:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0
    mov x20, x1

    adrp x21, g_fs_mounted
    add x21, x21, :lo12:g_fs_mounted
    ldr x22, [x21]
    cbz x22, read_inode_not_mounted

    adrp x21, g_fs_inode_count
    add x21, x21, :lo12:g_fs_inode_count
    ldr w22, [x21]
    cmp x19, x22
    b.hs read_inode_oob

    lsr x21, x19, #4
    and x22, x19, #15
    lsl x22, x22, #8

    adrp x23, g_fs_inode_table_lba
    add x23, x23, :lo12:g_fs_inode_table_lba
    ldr x23, [x23]
    add x21, x23, x21

    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x21
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne read_inode_read_fail

    add x24, x23, x22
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
read_inode_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_read_inode, . - afs_read_inode

// ------------------------------------------------------------
// afs_write_inode(inode_num, buffer) -> x0 (0=ok, <0=error)
// ------------------------------------------------------------
.global afs_write_inode
.type afs_write_inode, @function
afs_write_inode:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0
    mov x20, x1

    adrp x21, g_fs_mounted
    add x21, x21, :lo12:g_fs_mounted
    ldr x22, [x21]
    cbz x22, write_inode_not_mounted

    adrp x21, g_fs_inode_count
    add x21, x21, :lo12:g_fs_inode_count
    ldr w22, [x21]
    cmp x19, x22
    b.hs write_inode_oob

    lsr x21, x19, #4
    and x22, x19, #15
    lsl x22, x22, #8

    adrp x23, g_fs_inode_table_lba
    add x23, x23, :lo12:g_fs_inode_table_lba
    ldr x23, [x23]
    add x21, x23, x21

    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x23, sp
    mov x0, x21
    mov x1, x23
    bl afs_read_fs_block
    cmp x0, #8
    b.ne write_inode_io_fail

    add x24, x23, x22
    mov x0, x24
    mov x1, x20
    mov x2, #AINAFS_INODE_SIZE
    bl memcpy

    mov x0, x21
    mov x1, x23
    bl afs_write_fs_block
    cmp x0, #8
    b.ne write_inode_io_fail

    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #0
    b write_inode_done

write_inode_not_mounted:
    mov x0, #EINVAL
    b write_inode_done
write_inode_oob:
    mov x0, #ENOENT
    b write_inode_done
write_inode_io_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
write_inode_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_write_inode, . - afs_write_inode

// ------------------------------------------------------------
// afs_alloc_block() -> x0 (fsblk or <0 error)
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

    adrp x19, g_fs_mounted
    add x19, x19, :lo12:g_fs_mounted
    ldr x20, [x19]
    cbz x20, alloc_block_not_mounted

    adrp x19, g_fs_block_bitmap_lba
    add x19, x19, :lo12:g_fs_block_bitmap_lba
    ldr x20, [x19]

    adrp x21, g_fs_block_bitmap_blocks
    add x21, x21, :lo12:g_fs_block_bitmap_blocks
    ldr w21, [x21]

    adrp x22, g_fs_total_blocks
    add x22, x22, :lo12:g_fs_total_blocks
    ldr x23, [x22]

    mov x24, #0

scan_bitmap_blocks:
    cmp x24, x21
    b.hs alloc_block_full

    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x26, sp
    mov x0, x20
    add x0, x0, x24
    mov x1, x26
    bl afs_read_fs_block
    cmp x0, #8
    b.ne alloc_block_io_fail

    mov x27, x26
    mov x28, #0

scan_bytes:
    cmp x28, #AINAFS_BLOCK_SIZE
    b.hs next_bitmap_block

    ldrb w9, [x27, x28]
    cmp w9, #0xFF
    beq byte_full

    mov x10, #0
find_bit:
    tbz w9, 0, found_bit
    lsr w9, w9, #1
    add x10, x10, #1
    cmp x10, #8
    b.ne find_bit

byte_full:
    add x28, x28, #1
    b scan_bytes

found_bit:
    mov x0, x24
    lsl x0, x0, #15
    add x0, x0, x28
    lsl x0, x0, #3
    add x0, x0, x10

    cmp x0, x23
    b.hs next_bitmap_block

    mov w9, #1
    lsl w9, w9, w10
    ldrb w11, [x27, x28]
    orr w9, w9, w11
    strb w9, [x27, x28]

    mov x22, x0
    mov x0, x20
    add x0, x0, x24
    mov x1, x26
    bl afs_write_fs_block
    cmp x0, #8
    b.ne alloc_block_io_fail

    mov x0, x22
    add sp, sp, #AINAFS_BLOCK_SIZE
    b alloc_block_done

next_bitmap_block:
    add sp, sp, #AINAFS_BLOCK_SIZE
    add x24, x24, #1
    b scan_bitmap_blocks

alloc_block_full:
    mov x0, #ENOSPC
    b alloc_block_done
alloc_block_io_fail:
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
// ------------------------------------------------------------
.global afs_free_block
.type afs_free_block, @function
afs_free_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0

    adrp x20, g_fs_mounted
    add x20, x20, :lo12:g_fs_mounted
    ldr x21, [x20]
    cbz x21, free_block_not_mounted

    adrp x20, g_fs_block_bitmap_lba
    add x20, x20, :lo12:g_fs_block_bitmap_lba
    ldr x20, [x20]

    adrp x21, g_fs_block_bitmap_blocks
    add x21, x21, :lo12:g_fs_block_bitmap_blocks
    ldr w21, [x21]

    lsr x22, x19, #15
    and x23, x19, #0x7FFF
    lsr x24, x23, #3
    and x25, x23, #7

    cmp x22, x21
    b.hs free_block_oob

    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x26, sp
    mov x0, x20
    add x0, x0, x22
    mov x1, x26
    bl afs_read_fs_block
    cmp x0, #8
    b.ne free_block_io_fail

    ldrb w9, [x26, x24]
    mov w10, #1
    lsl w10, w10, w25
    mvn w10, w10
    and w9, w9, w10
    strb w9, [x26, x24]

    mov x0, x20
    add x0, x0, x22
    mov x1, x26
    bl afs_write_fs_block
    cmp x0, #8
    b.ne free_block_io_fail

    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #0
    b free_block_done

free_block_not_mounted:
free_block_oob:
    mov x0, #EINVAL
    b free_block_done
free_block_io_fail:
    add sp, sp, #AINAFS_BLOCK_SIZE
    mov x0, #EIO
free_block_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_free_block, . - afs_free_block

// ------------------------------------------------------------
// afs_lookup(dir_inode, name, name_len) -> x0 (inode_num or <0 error)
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

    mov x19, x0
    mov x20, x1
    mov x21, x2

    sub sp, sp, #AINAFS_INODE_SIZE
    mov x22, sp
    mov x0, x19
    mov x1, x22
    bl afs_read_inode
    cbnz x0, lookup_fail

    ldrh w23, [x22, #0x1C]
    cmp w23, #IFLAG_DIR
    b.ne lookup_not_dir

    mov x24, #0
lookup_loop:
    cmp x24, #AINAFS_DIRECT_BLOCKS
    b.hs lookup_not_found

    lsl x27, x24, #3
    add x27, x27, #0x20
    ldr x23, [x22, x27]
    cbz x23, lookup_advance_block

    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x25, sp
    mov x0, x23
    mov x1, x25
    bl afs_read_fs_block
    cmp x0, #8
    b.ne lookup_read_fail

    mov x26, #0
lookup_scan:
    cmp x26, #AINAFS_BLOCK_SIZE
    b.hs lookup_next_block

    ldr x27, [x25, x26]
    add x28, x25, x26
    ldrb w28, [x28, #8]
    cbz w28, lookup_next_block
    cbz x27, lookup_next_entry

    cmp w28, w21
    b.ne lookup_next_entry

    add x9, x25, x26
    add x9, x9, #12
    mov x0, x9
    mov x1, x20
    mov x2, x21
    bl memcmp
    cbz x0, lookup_found

lookup_next_entry:
    add x10, x28, #12
    add x10, x10, #3
    and x10, x10, #-4
    add x26, x26, x10
    b lookup_scan

lookup_next_block:
    add sp, sp, #AINAFS_BLOCK_SIZE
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
    mov x0, #ENOENT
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

// ------------------------------------------------------------
// afs_read_dir(dir_inode=x0, out=x1, cap=x2) -> bytes written / -errno
// ------------------------------------------------------------
.type afs_read_dir, @function
afs_read_dir:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0

    sub sp, sp, #AINAFS_INODE_SIZE
    mov x23, sp
    mov x0, x19
    mov x1, x23
    bl afs_read_inode
    cbnz x0, readdir_fail_inode
    ldrh w9, [x23, #0x1C]
    cmp w9, #IFLAG_DIR
    b.ne readdir_notdir

    mov x24, #0
readdir_block_loop:
    cmp x24, #AINAFS_DIRECT_BLOCKS
    b.hs readdir_done
    lsl x27, x24, #3
    add x27, x27, #0x20
    ldr x11, [x23, x27]
    cbz x11, readdir_adv_block
    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x25, sp
    mov x0, x11
    mov x1, x25
    bl afs_read_fs_block
    cmp x0, #8
    b.ne readdir_fail_block
    mov x26, #0
readdir_scan:
    add x27, x26, #12
    cmp x27, #AINAFS_BLOCK_SIZE
    b.hi readdir_pop_block
    ldr x27, [x25, x26]
    add x11, x25, x26
    ldrb w28, [x11, #8]
    cbz w28, readdir_pop_block
    cbz x27, readdir_advance
    cmp w28, #1
    b.ne readdir_check_dd
    ldrb w10, [x11, #12]
    cmp w10, #0x2E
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
    b.hi readdir_pop_done
    add x11, x20, x22
    mov x12, #0
readdir_zero:
    cmp x12, #64
    b.hs readdir_zero_done
    str xzr, [x11, x12]
    add x12, x12, #8
    b readdir_zero
readdir_zero_done:
    add x14, x25, x26
    add x14, x14, #12
    mov x13, #56
    cmp x28, x13
    csel x13, x28, x13, lo
    mov x12, #0
readdir_copy:
    cmp x12, x13
    b.hs readdir_copy_done
    ldrb w15, [x14, x12]
    strb w15, [x11, x12]
    add x12, x12, #1
    b readdir_copy
readdir_copy_done:
    str w27, [x11, #56]
    ldrb w12, [x25, x26]
    ldrb w12, [x14, #-3]
    str w12, [x11, #60]
    add x22, x22, #64
readdir_advance:
    add x26, x26, #12
    add x26, x26, x28
    add x26, x26, #3
    and x26, x26, #-4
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
// afs_create(dir_inode, name, name_len, mode) -> x0 (new_inode or <0)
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

    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3

    adrp x23, g_fs_mounted
    add x23, x23, :lo12:g_fs_mounted
    ldr x24, [x23]
    cbz x24, create_not_mounted

    cbz x21, create_invalid_name
    cmp x21, #255
    b.hi create_invalid_name

    sub sp, sp, #AINAFS_INODE_SIZE
    mov x25, sp
    mov x0, x19
    mov x1, x25
    bl afs_read_inode
    cbnz x0, create_parent_read_fail

    ldrh w26, [x25, #0x1C]
    cmp w26, #IFLAG_DIR
    b.ne create_not_dir

    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl afs_lookup
    cmp x0, #0
    b.ge create_exists

    and w26, w22, #IFMT
    cmp w26, #IFREG
    beq create_mode_ok
    cmp w26, #IFDIR
    beq create_mode_ok
    mov x0, #EINVAL
    b create_done

create_mode_ok:
    bl afs_alloc_inode
    tbnz x0, #63, create_done
    cbz x0, create_done
    mov x26, x0

    sub sp, sp, #AINAFS_INODE_SIZE
    mov x27, sp
    mov x0, x27
    mov x1, #AINAFS_INODE_SIZE
    bl memzero

    strh w22, [x27, #0x00]
    mov w23, #1
    str w23, [x27, #0x14]
    and w23, w22, #IFMT
    cmp w23, #IFDIR
    mov w23, #IFLAG_REG
    b.ne create_flags_done
    mov w23, #IFLAG_DIR
create_flags_done:
    str w23, [x27, #0x1C]

    mov x0, x26
    mov x1, x27
    bl afs_write_inode
    cbnz x0, create_inode_write_fail

    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x26
    bl afs_add_dir_entry
    cbnz x0, create_dir_entry_fail

    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, x26
    b create_done

create_not_mounted:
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
create_dir_entry_fail:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
create_done:
    add sp, sp, #AINAFS_INODE_SIZE
create_done_nobuf:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_create, . - afs_create

// ------------------------------------------------------------
// afs_resolve_path(path=x0) -> x0 (inode_num or <0 error)
//   Resolves "/a/b/c" from g_fs_root_inode.
// ------------------------------------------------------------
.global afs_resolve_path
.type afs_resolve_path, @function
afs_resolve_path:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    cbz x0, resolve_einval
    ldrb w1, [x0]
    cbz w1, resolve_einval

    adrp x1, g_fs_root_inode
    add x1, x1, :lo12:g_fs_root_inode
    ldr x19, [x1]                      // cur_inode

    mov x20, x0                        // cursor
resolve_skip_slashes:
    ldrb w1, [x20]
    cmp w1, #'/'
    b.ne resolve_check_end
    add x20, x20, #1
    b resolve_skip_slashes
resolve_check_end:
    cbz w1, resolve_found              // path was "/"

resolve_comp_loop:
    mov x21, x20                       // comp start
    mov x22, #0                        // comp len
resolve_comp_scan:
    ldrb w1, [x20]
    cbz w1, resolve_comp_done
    cmp w1, #'/'
    b.eq resolve_comp_done
    add x20, x20, #1
    add x22, x22, #1
    b resolve_comp_scan
resolve_comp_done:
    cbz x22, resolve_found
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl afs_lookup
    cmp x0, #0
    b.lt resolve_done
    mov x19, x0

    ldrb w1, [x20]
    cbz w1, resolve_found
resolve_skip_sep:
    ldrb w1, [x20]
    cmp w1, #'/'
    b.ne resolve_check_next
    add x20, x20, #1
    b resolve_skip_sep
resolve_check_next:
    cbz w1, resolve_found
    b resolve_comp_loop

resolve_found:
    mov x0, x19
    b resolve_done
resolve_einval:
    mov x0, #EINVAL
resolve_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_resolve_path, . - afs_resolve_path

// ------------------------------------------------------------
// afs_create_file(path=x0, mode=x1) -> x0 (inode_num or <0 error)
//   Creates a regular file (and missing parent directory if "/swap/...")
//   if it does not already exist; returns existing inode if present.
// ------------------------------------------------------------
.global afs_create_file
.type afs_create_file, @function
afs_create_file:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                        // path
    mov x20, x1                        // mode
    cbz x20, acf_default_mode
    b acf_have_mode
acf_default_mode:
    mov x20, #SWAP_MODE_REG
acf_have_mode:

    adrp x21, g_fs_mounted
    add x21, x21, :lo12:g_fs_mounted
    ldr x21, [x21]
    cbz x21, acf_einval

    cbz x19, acf_einval
    ldrb w1, [x19]
    cbz w1, acf_einval

    // Check if already exists
    mov x0, x19
    bl afs_resolve_path
    cmp x0, #0
    b.ge acf_done

    // Walk path components, creating missing intermediate directories
    adrp x21, g_fs_root_inode
    add x21, x21, :lo12:g_fs_root_inode
    ldr x21, [x21]                      // parent inode
    mov x22, x19                        // cursor
acf_skip_lead:
    ldrb w1, [x22]
    cmp w1, #'/'
    b.ne acf_walk_loop
    add x22, x22, #1
    b acf_skip_lead

acf_walk_loop:
    mov x23, x22                        // segment start
    mov x24, #0                         // segment len
acf_seg_scan:
    ldrb w1, [x22]
    cbz w1, acf_last_seg
    cmp w1, #'/'
    b.eq acf_mid_seg
    add x22, x22, #1
    add x24, x24, #1
    b acf_seg_scan

acf_mid_seg:
    cbz x24, acf_einval
    mov x0, x21
    mov x1, x23
    mov x2, x24
    bl afs_lookup
    cmp x0, #0
    b.ge acf_mid_exists
    // Create intermediate directory
    mov x0, x21
    mov x1, x23
    mov x2, x24
    mov x3, #SWAP_MODE_DIR
    bl afs_create
    cmp x0, #0
    b.lt acf_done
acf_mid_exists:
    mov x21, x0
acf_skip_mid:
    ldrb w1, [x22]
    cmp w1, #'/'
    b.ne acf_walk_loop
    add x22, x22, #1
    b acf_skip_mid

acf_last_seg:
    cbz x24, acf_einval
    mov x0, x21
    mov x1, x23
    mov x2, x24
    mov x3, x20
    bl afs_create
    b acf_done

acf_einval:
    mov x0, #EINVAL
acf_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_create_file, . - afs_create_file

// ------------------------------------------------------------
// Helper: afs_get_block_ptr(inode_buf=x0, lbn=x1, alloc_if_missing=x2)
//   -> x0 = fsblk (>0) or 0 (hole) or <0 (error).
//   Supports direct[12] and indirect1[512] (covers up to 524 * 4 KiB).
// ------------------------------------------------------------
afs_get_block_ptr:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                        // inode_buf
    mov x20, x1                        // lbn
    mov x21, x2                        // alloc_flag

    cmp x20, #AINAFS_DIRECT_BLOCKS
    b.hs agbp_indirect1

    lsl x22, x20, #3
    add x22, x22, #0x20
    ldr x0, [x19, x22]
    cbnz x0, agbp_done
    cbz x21, agbp_done

    bl afs_alloc_block
    tbnz x0, #63, agbp_done
    str x0, [x19, x22]
    ldr w1, [x19, #0x18]
    add w1, w1, #1
    str w1, [x19, #0x18]
    b agbp_done

agbp_indirect1:
    sub x22, x20, #AINAFS_DIRECT_BLOCKS
    cmp x22, #AINAFS_INDIRECT_PER_BLOCK
    b.hs agbp_efbig

    ldr x23, [x19, #0x80]              // indirect1 fsblk
    cbnz x23, agbp_have_ind1
    cbz x21, agbp_hole
    bl afs_alloc_block
    tbnz x0, #63, agbp_done
    mov x23, x0
    str x23, [x19, #0x80]
    ldr w1, [x19, #0x18]
    add w1, w1, #1
    str w1, [x19, #0x18]
    // Zero new indirect block
    adrp x24, g_afs_ind_scratch
    add x24, x24, :lo12:g_afs_ind_scratch
    mov x0, x24
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
    mov x0, x23
    mov x1, x24
    bl afs_write_fs_block
    cmp x0, #8
    b.ne agbp_eio

agbp_have_ind1:
    adrp x24, g_afs_ind_scratch
    add x24, x24, :lo12:g_afs_ind_scratch
    mov x0, x23
    mov x1, x24
    bl afs_read_fs_block
    cmp x0, #8
    b.ne agbp_eio

    ldr x0, [x24, x22, lsl #3]
    cbnz x0, agbp_done
    cbz x21, agbp_done

    bl afs_alloc_block
    tbnz x0, #63, agbp_done
    str x0, [x24, x22, lsl #3]
    mov x22, x0
    mov x0, x23
    mov x1, x24
    bl afs_write_fs_block
    cmp x0, #8
    b.ne agbp_eio
    ldr w1, [x19, #0x18]
    add w1, w1, #1
    str w1, [x19, #0x18]
    mov x0, x22
    b agbp_done

agbp_hole:
    mov x0, #0
    b agbp_done
agbp_efbig:
    mov x0, #EINVAL
    b agbp_done
agbp_eio:
    mov x0, #EIO
agbp_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// afs_read_file(inode_num=x0, offset=x1, buf=x2, len=x3)
//   -> x0 (bytes read or <0 error)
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

    mov x19, x0                        // inode_num
    mov x20, x1                        // offset
    mov x21, x2                        // dst buf
    mov x22, x3                        // remaining len

    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbz x9, arf_einval
    cbz x22, arf_zero

    sub sp, sp, #AINAFS_INODE_SIZE
    mov x23, sp                        // inode
    mov x0, x19
    mov x1, x23
    bl afs_read_inode
    cbnz x0, arf_inode_err

    ldr w24, [x23, #0x04]              // file size
    cmp x20, x24
    b.hs arf_eof
    sub x25, x24, x20                  // avail = size - offset
    cmp x22, x25
    csel x22, x25, x22, hi             // len = min(len, avail)

    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x26, sp                        // block scratch
    mov x27, #0                        // bytes_read

arf_loop:
    cbz x22, arf_done
    lsr x9, x20, #12                   // lbn
    and x10, x20, #0xFFF               // blk_off
    mov x11, #AINAFS_BLOCK_SIZE
    sub x11, x11, x10
    cmp x22, x11
    csel x28, x22, x11, lo             // chunk

    mov x0, x23
    mov x1, x9
    mov x2, #0                         // do not allocate on read
    bl afs_get_block_ptr
    cmp x0, #0
    b.lt arf_io_err
    cbz x0, arf_zero_chunk

    mov x1, x26
    bl afs_read_fs_block
    cmp x0, #8
    b.ne arf_io_err

    add x0, x21, x27
    add x1, x26, x10
    mov x2, x28
    bl memcpy
    b arf_adv

arf_zero_chunk:
    add x0, x21, x27
    mov x1, x28
    bl memzero

arf_adv:
    add x27, x27, x28
    add x20, x20, x28
    sub x22, x22, x28
    b arf_loop

arf_done:
    add sp, sp, #AINAFS_BLOCK_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, x27
    b arf_ret
arf_eof:
    add sp, sp, #AINAFS_INODE_SIZE
arf_zero:
    mov x0, #0
    b arf_ret
arf_io_err:
    add sp, sp, #AINAFS_BLOCK_SIZE
arf_inode_err:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b arf_ret
arf_einval:
    mov x0, #EINVAL
arf_ret:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_read_file, . - afs_read_file

// ------------------------------------------------------------
// afs_write_file(inode_num=x0, offset=x1, buf=x2, len=x3)
//   -> x0 (bytes written or <0 error)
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

    mov x19, x0                        // inode_num
    mov x20, x1                        // offset
    mov x21, x2                        // src buf
    mov x22, x3                        // remaining len

    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbz x9, awf_einval
    cbz x22, awf_zero

    sub sp, sp, #AINAFS_INODE_SIZE
    mov x23, sp                        // inode
    mov x0, x19
    mov x1, x23
    bl afs_read_inode
    cbnz x0, awf_inode_err

    sub sp, sp, #AINAFS_BLOCK_SIZE
    mov x26, sp                        // block scratch
    mov x27, #0                        // bytes_written
    mov x24, #0                        // inode_dirty

awf_loop:
    cbz x22, awf_flush_inode
    lsr x9, x20, #12                   // lbn
    and x10, x20, #0xFFF               // blk_off
    mov x11, #AINAFS_BLOCK_SIZE
    sub x11, x11, x10
    cmp x22, x11
    csel x28, x22, x11, lo             // chunk

    mov x0, x23
    mov x1, x9
    mov x2, #1                         // allocate if missing
    bl afs_get_block_ptr
    cmp x0, #0
    b.lt awf_io_err
    mov x25, x0                        // fsblk
    mov x24, #1

    cmp x28, #AINAFS_BLOCK_SIZE
    b.eq awf_full_block
    mov x0, x25
    mov x1, x26
    bl afs_read_fs_block
    cmp x0, #8
    b.ne awf_io_err
    b awf_copy_in
awf_full_block:
    mov x0, x26
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
awf_copy_in:
    add x0, x26, x10
    add x1, x21, x27
    mov x2, x28
    bl memcpy

    mov x0, x25
    mov x1, x26
    bl afs_write_fs_block
    cmp x0, #8
    b.ne awf_io_err

    add x27, x27, x28
    add x20, x20, x28
    sub x22, x22, x28

    // Update inode size if offset > size
    ldr w9, [x23, #0x04]
    cmp x20, x9
    b.ls awf_loop
    str w20, [x23, #0x04]
    b awf_loop

awf_flush_inode:
    cbz x24, awf_done
    mov x0, x19
    mov x1, x23
    bl afs_write_inode
    cbnz x0, awf_io_err

awf_done:
    add sp, sp, #AINAFS_BLOCK_SIZE
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, x27
    b awf_ret
awf_zero:
    mov x0, #0
    b awf_ret
awf_io_err:
    add sp, sp, #AINAFS_BLOCK_SIZE
awf_inode_err:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO
    b awf_ret
awf_einval:
    mov x0, #EINVAL
awf_ret:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_write_file, . - afs_write_file

// ------------------------------------------------------------
// Swap file helpers wired to /swap/pagefile.swp
//   afs_swap_init(size_bytes=x0; 0 -> SWAP_DEFAULT_BYTES) -> x0
//   afs_swap_read_page(swap_slot=x0, dst_page=x1) -> x0 (0=ok, <0=err)
//   afs_swap_write_page(swap_slot=x0, src_page=x1) -> x0 (0=ok, <0=err)
// ------------------------------------------------------------
.global afs_swap_init
.type afs_swap_init, @function
afs_swap_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0
    cbnz x19, asi_have_size
    movz x19, #(SWAP_DEFAULT_BYTES & 0xFFFF)
    movk x19, #((SWAP_DEFAULT_BYTES >> 16) & 0xFFFF), lsl #16
asi_have_size:

    adrp x0, swap_full_path
    add x0, x0, :lo12:swap_full_path
    mov x1, #SWAP_MODE_REG
    bl afs_create_file
    cmp x0, #0
    b.lt asi_done
    mov x20, x0                        // swap inode

    // Extend swap inode size to g_swap_size so reads of un-written slots
    // observe zero-filled holes instead of EOF -> EIO.
    sub sp, sp, #AINAFS_INODE_SIZE
    mov x0, x20
    mov x1, sp
    bl afs_read_inode
    cbnz x0, asi_inode_err
    ldr w1, [sp, #0x04]
    cmp x19, x1
    b.ls asi_inode_ok
    str w19, [sp, #0x04]
    mov x0, x20
    mov x1, sp
    bl afs_write_inode
    cbnz x0, asi_inode_err
asi_inode_ok:
    add sp, sp, #AINAFS_INODE_SIZE

    adrp x0, g_swap_inode
    add x0, x0, :lo12:g_swap_inode
    str x20, [x0]
    adrp x0, g_swap_size
    add x0, x0, :lo12:g_swap_size
    str x19, [x0]
    adrp x0, g_swap_ready
    add x0, x0, :lo12:g_swap_ready
    mov x1, #1
    str x1, [x0]
    mov x0, #0
    b asi_done

asi_inode_err:
    add sp, sp, #AINAFS_INODE_SIZE
    mov x0, #EIO

asi_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_swap_init, . - afs_swap_init

.global afs_swap_read_page
.type afs_swap_read_page, @function
afs_swap_read_page:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0                        // swap_slot
    mov x20, x1                        // dst_page

    adrp x9, g_swap_ready
    add x9, x9, :lo12:g_swap_ready
    ldr x9, [x9]
    cbz x9, asr_noent

    // Bounds check: (slot + 1) * 4096 <= g_swap_size
    add x10, x19, #1
    lsl x10, x10, #12
    adrp x11, g_swap_size
    add x11, x11, :lo12:g_swap_size
    ldr x11, [x11]
    cmp x10, x11
    b.hi asr_einval

    adrp x0, g_swap_inode
    add x0, x0, :lo12:g_swap_inode
    ldr x0, [x0]
    lsl x1, x19, #12                   // offset = slot * 4096
    mov x2, x20
    mov x3, #AINAFS_BLOCK_SIZE
    bl afs_read_file
    cmp x0, #AINAFS_BLOCK_SIZE
    b.ne asr_err
    mov x0, #0
    b asr_done
asr_noent:
    mov x0, #ENOENT
    b asr_done
asr_einval:
    mov x0, #EINVAL
    b asr_done
asr_err:
    mov x0, #EIO
asr_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_swap_read_page, . - afs_swap_read_page

.global afs_swap_write_page
.type afs_swap_write_page, @function
afs_swap_write_page:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0                        // swap_slot
    mov x20, x1                        // src_page

    adrp x9, g_swap_ready
    add x9, x9, :lo12:g_swap_ready
    ldr x9, [x9]
    cbz x9, asw_noent                  // fixed: fail when swap is NOT ready

    // Bounds check: (slot + 1) * 4096 <= g_swap_size
    add x10, x19, #1
    lsl x10, x10, #12
    adrp x11, g_swap_size
    add x11, x11, :lo12:g_swap_size
    ldr x11, [x11]
    cmp x10, x11
    b.hi asw_einval

    adrp x0, g_swap_inode
    add x0, x0, :lo12:g_swap_inode
    ldr x0, [x0]
    lsl x1, x19, #12                   // offset = slot * 4096
    mov x2, x20
    mov x3, #AINAFS_BLOCK_SIZE
    bl afs_write_file
    cmp x0, #AINAFS_BLOCK_SIZE
    b.ne asw_err
    mov x0, #0
    b asw_done
asw_noent:
    mov x0, #ENOENT
    b asw_done
asw_einval:
    mov x0, #EINVAL
    b asw_done
asw_err:
    mov x0, #EIO
asw_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_swap_write_page, . - afs_swap_write_page