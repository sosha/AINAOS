// fs/ainafs/ainafs.S — AINA-FS core implementation + swap file support.
//
// On-disk format (little-endian):
//
// Superblock (block 0, 4 KiB):
//   0x000   u32  magic          0x41494E41 ("AINA")
//   0x004   u32  version        1 (legacy) or 2 (two-block redo journal)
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
.equ AINAFS_VERSION_JOURNAL,    2
.equ AFS_JOURNAL_BLOCKS,        2
.equ AFS_JOURNAL_VERSION,       1
.equ AFS_JOURNAL_COMMITTED,     1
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

.global g_fs_version
g_fs_version:
    .zero 8

.global g_fs_journal_start
g_fs_journal_start:
    .zero 8

g_afs_journal_lock:
    .zero 4
.balign 8
.global g_afs_journal_seq
g_afs_journal_seq:
    .zero 4
.balign 8
.global g_afs_journal_header
g_afs_journal_header:
    .skip AINAFS_BLOCK_SIZE
.global g_afs_journal_data
g_afs_journal_data:
    .skip AINAFS_BLOCK_SIZE

#ifdef AFS_SELFTEST
.global g_afs_journal_fault_stage
g_afs_journal_fault_stage:
    .word 0                         // 1 = stop after durable commit record
    .balign 8
#endif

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

    // Reject corrupt/out-of-range inode pointers before translating to an
    // eMMC sector. Mount validates the partition geometry before publishing
    // g_fs_total_blocks.
    adrp x9, g_fs_total_blocks
    add x9, x9, :lo12:g_fs_total_blocks
    ldr x9, [x9]
    cmp x19, x9
    b.hs afs_rfb_range_fail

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
afs_rfb_range_fail:
    mov x0, #EIO
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_read_fs_block, . - afs_read_fs_block

.global afs_write_fs_block_raw
.type afs_write_fs_block_raw, @function
afs_write_fs_block_raw:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0
    mov x20, x1

    adrp x9, g_fs_total_blocks
    add x9, x9, :lo12:g_fs_total_blocks
    ldr x9, [x9]
    cmp x19, x9
    b.hs afs_wfb_range_fail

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
afs_wfb_range_fail:
    mov x0, #EIO
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_write_fs_block_raw, . - afs_write_fs_block_raw

// afs_write_fs_block(fsblk, src) journals each 4 KiB metadata after-image
// on v2 filesystems. The v2 journal is a single-record redo log: payload is
// flushed first, then a checksummed committed header, then the home block,
// then the header is cleared. A crash after the commit marker is replayable.
// File data writes explicitly use afs_write_fs_block_raw after writing data;
// the following inode/indirect metadata write is journaled and flushes the
// preceding data before making its pointers durable.
.global afs_write_fs_block
.type afs_write_fs_block, @function
afs_write_fs_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1

    adrp x9, g_fs_version
    add x9, x9, :lo12:g_fs_version
    ldr x9, [x9]
    cmp x9, #AINAFS_VERSION_JOURNAL
    b.lo afs_wfb_direct
    adrp x9, g_fs_journal_start
    add x9, x9, :lo12:g_fs_journal_start
    ldr x9, [x9]
    cmp x19, x9
    b.hs afs_wfb_journal_range_fail

    bl afs_journal_lock_acquire
    mov x0, x19
    mov x1, x20
    bl afs_journal_write_block
    mov x21, x0
    bl afs_journal_lock_release
    mov x0, x21
    b afs_wfb_return

afs_wfb_direct:
    mov x0, x19
    mov x1, x20
    bl afs_write_fs_block_raw
    b afs_wfb_return
afs_wfb_journal_range_fail:
    mov x0, #EIO
afs_wfb_return:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_write_fs_block, . - afs_write_fs_block

.type afs_journal_lock_acquire, @function
afs_journal_lock_acquire:
    adrp x9, g_afs_journal_lock
    add x9, x9, :lo12:g_afs_journal_lock
1:
    ldaxr w10, [x9]
    cbnz w10, 1b
    mov w10, #1
    stxr w11, w10, [x9]
    cbnz w11, 1b
    ret
.type afs_journal_lock_release, @function
afs_journal_lock_release:
    adrp x9, g_afs_journal_lock
    add x9, x9, :lo12:g_afs_journal_lock
    stlr wzr, [x9]
    ret

// afs_journal_write_block(target=x0, src=x1) -> x0 (8 or -EIO)
.type afs_journal_write_block, @function
afs_journal_write_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                      // target block
    mov x20, x1                      // after-image

    // Keep the log record stable before publishing its commit header.
    adrp x9, g_fs_journal_start
    add x9, x9, :lo12:g_fs_journal_start
    ldr x21, [x9]
    add x0, x21, #1
    mov x1, x20
    bl afs_write_fs_block_raw
    cmp x0, #8
    b.ne afs_journal_write_fail
    bl mmc_flush
    cbnz x0, afs_journal_write_fail

    // Header: magic, version, state, reserved, target, payload CRC, seq,
    // header CRC. The CRC covers bytes [0,32).
    adrp x22, g_afs_journal_header
    add x22, x22, :lo12:g_afs_journal_header
    mov x0, x22
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
    movz w9, #0x4641
    movk w9, #0x4A53, lsl #16
    str w9, [x22, #0]
    mov w9, #AFS_JOURNAL_VERSION
    str w9, [x22, #4]
    mov w9, #AFS_JOURNAL_COMMITTED
    str w9, [x22, #8]
    str x19, [x22, #16]
    mov x0, #0xFFFFFFFF
    mov x1, x20
    mov x2, #AINAFS_BLOCK_SIZE
    bl afs_crc32
    mvn w23, w0
    str w23, [x22, #24]
    // Incrementing sequence number (wrap is harmless for this single slot).
    adrp x9, g_afs_journal_seq
    add x9, x9, :lo12:g_afs_journal_seq
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x22, #28]
    str w10, [x9]
    mov x0, #0xFFFFFFFF
    mov x1, x22
    mov x2, #32
    bl afs_crc32
    mvn w0, w0
    str w0, [x22, #32]

    mov x0, x21
    mov x1, x22
    bl afs_write_fs_block_raw
    cmp x0, #8
    b.ne afs_journal_write_fail
    bl mmc_flush
    cbnz x0, afs_journal_write_fail

#ifdef AFS_SELFTEST
    adrp x9, g_afs_journal_fault_stage
    add x9, x9, :lo12:g_afs_journal_fault_stage
    ldr w9, [x9]
    cmp w9, #1
    b.eq afs_journal_write_fail
#endif

    mov x0, x19
    mov x1, x20
    bl afs_write_fs_block_raw
    cmp x0, #8
    b.ne afs_journal_write_fail
    bl mmc_flush
    cbnz x0, afs_journal_write_fail

    mov x0, x22
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
    mov x0, x21
    mov x1, x22
    bl afs_write_fs_block_raw
    cmp x0, #8
    b.ne afs_journal_write_fail
    bl mmc_flush
    cbnz x0, afs_journal_write_fail
    mov x0, #8
    b afs_journal_write_done

afs_journal_write_fail:
    mov x0, #EIO
afs_journal_write_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// afs_journal_replay() -> 0 or -EIO. A valid committed record is replayed
// idempotently. An absent/uncommitted header is ignored; a committed record
// with a bad checksum or invalid target blocks writable mount.
.type afs_journal_replay, @function
afs_journal_replay:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    adrp x9, g_fs_journal_start
    add x9, x9, :lo12:g_fs_journal_start
    ldr x19, [x9]
    adrp x20, g_afs_journal_header
    add x20, x20, :lo12:g_afs_journal_header
    mov x0, x19
    mov x1, x20
    bl afs_read_fs_block
    cmp x0, #8
    b.ne afs_journal_replay_fail

    ldr w9, [x20, #0]
    movz w10, #0x4641
    movk w10, #0x4A53, lsl #16
    cmp w9, w10
    b.ne afs_journal_replay_clean
    ldr w9, [x20, #4]
    cmp w9, #AFS_JOURNAL_VERSION
    b.ne afs_journal_replay_fail
    ldr w9, [x20, #8]
    cmp w9, #AFS_JOURNAL_COMMITTED
    b.ne afs_journal_replay_clean

    mov x0, #0xFFFFFFFF
    mov x1, x20
    mov x2, #32
    bl afs_crc32
    mvn w0, w0
    ldr w9, [x20, #32]
    cmp w0, w9
    b.ne afs_journal_replay_fail

    ldr x21, [x20, #16]             // target FS block
    adrp x9, g_fs_total_blocks
    add x9, x9, :lo12:g_fs_total_blocks
    ldr x9, [x9]
    cmp x21, x9
    b.hs afs_journal_replay_fail
    // Valid targets are strictly before the journal's two-block tail.
    cmp x19, x21
    b.ls afs_journal_replay_fail

    adrp x22, g_afs_journal_data
    add x22, x22, :lo12:g_afs_journal_data
    add x0, x19, #1
    mov x1, x22
    bl afs_read_fs_block
    cmp x0, #8
    b.ne afs_journal_replay_fail
    mov x0, #0xFFFFFFFF
    mov x1, x22
    mov x2, #AINAFS_BLOCK_SIZE
    bl afs_crc32
    mvn w0, w0
    ldr w9, [x20, #24]
    cmp w0, w9
    b.ne afs_journal_replay_fail

    mov x0, x21
    mov x1, x22
    bl afs_write_fs_block_raw
    cmp x0, #8
    b.ne afs_journal_replay_fail
    bl mmc_flush
    cbnz x0, afs_journal_replay_fail

    mov x0, x20
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
    mov x0, x19
    mov x1, x20
    bl afs_write_fs_block_raw
    cmp x0, #8
    b.ne afs_journal_replay_fail
    bl mmc_flush
    cbnz x0, afs_journal_replay_fail

afs_journal_replay_clean:
    mov x0, #0
    b afs_journal_replay_done
afs_journal_replay_fail:
    mov x0, #EIO
afs_journal_replay_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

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

    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    str xzr, [x9]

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
    mov w28, w22
    cmp w22, #AINAFS_VERSION
    b.eq 1f
    cmp w22, #AINAFS_VERSION_JOURNAL
    b.ne mount_version_fail
1:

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

    // Validate every on-disk region against the caller's partition bounds
    // before publishing globals. partition_blocks is in 512-byte sectors;
    // AINA-FS blocks are 8 sectors.
    cbz x22, mount_layout_fail
    lsr x9, x20, #3
    cmp x22, x9
    b.hi mount_layout_fail
    cmp x23, #1
    b.lo mount_layout_fail
    cmp w24, #3
    b.lo mount_layout_fail
    cmp x27, #2
    b.lo mount_layout_fail
    cmp x27, x24
    b.hs mount_layout_fail
    cbz w26, mount_layout_fail

    // inode_end = inode_table_start + ceil(inode_count / 16)
    add x9, x24, #15
    lsr x9, x9, #4
    adds x10, x23, x9
    b.cs mount_layout_fail
    cmp x10, x22
    b.hi mount_layout_fail
    // Bitmap must follow the inode table and fit inside the filesystem.
    cmp x25, x10
    b.lo mount_layout_fail
    adds x10, x25, x26
    b.cs mount_layout_fail
    cmp x10, x22
    b.hi mount_layout_fail
    // Require enough bitmap bits to describe every filesystem block.
    lsr x9, x22, #15
    and x11, x22, #0x7FFF
    cbz x11, 1f
    add x9, x9, #1
1:
    cmp x26, x9
    b.lo mount_layout_fail
    cmp w28, #AINAFS_VERSION_JOURNAL
    b.ne 2f
    cmp x22, #AFS_JOURNAL_BLOCKS
    b.ls mount_layout_fail
    sub x9, x22, #AFS_JOURNAL_BLOCKS
    cmp x9, x10                    // journal must follow metadata regions
    b.lo mount_layout_fail
2:

    adrp x0, g_fs_superblock_lba
    add x0, x0, :lo12:g_fs_superblock_lba
    str x19, [x0]

    adrp x0, g_fs_total_blocks
    add x0, x0, :lo12:g_fs_total_blocks
    str x22, [x0]

    adrp x0, g_fs_version
    add x0, x0, :lo12:g_fs_version
    str x28, [x0]
    adrp x0, g_fs_journal_start
    add x0, x0, :lo12:g_fs_journal_start
    mov x1, #0
    cmp w28, #AINAFS_VERSION_JOURNAL
    b.ne 3f
    sub x1, x22, #AFS_JOURNAL_BLOCKS
3:
    str x1, [x0]
    adrp x0, g_afs_journal_lock
    add x0, x0, :lo12:g_afs_journal_lock
    stlr wzr, [x0]
    adrp x0, g_afs_journal_seq
    add x0, x0, :lo12:g_afs_journal_seq
    str wzr, [x0]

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

    // Do not expose a writable mount until any committed journal block has
    // been replayed successfully.
    adrp x0, g_fs_mounted
    add x0, x0, :lo12:g_fs_mounted
    str xzr, [x0]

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

    cmp w28, #AINAFS_VERSION_JOURNAL
    b.ne mount_replay_done
    bl afs_journal_replay
    cbnz x0, mount_replay_fail
mount_replay_done:
    adrp x0, g_fs_mounted
    add x0, x0, :lo12:g_fs_mounted
    mov x1, #1
    str x1, [x0]

    mov x0, #0
    b mount_done

mount_read_fail:
    mov x0, #EIO
    b mount_done
mount_layout_fail:
    mov x0, #EINVAL
    b mount_done
mount_replay_fail:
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

    // v2 journal blocks are permanently reserved even if a malformed bitmap
    // says they are free.
    adrp x9, g_fs_journal_start
    add x9, x9, :lo12:g_fs_journal_start
    ldr x9, [x9]
    cbz x9, alloc_check_total
    cmp x0, x9
    b.hs next_bitmap_block
alloc_check_total:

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
    b create_done_nobuf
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
//   Supports direct[12], indirect1[512], and indirect2[512*512].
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
    b.hs agbp_indirect2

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

agbp_indirect2:
    sub x22, x20, #AINAFS_DIRECT_BLOCKS
    sub x22, x22, #AINAFS_INDIRECT_PER_BLOCK
    mov x9, #262144
    cmp x22, x9
    b.hs agbp_efbig

    ldr x23, [x19, #0x88]              // indirect2 root
    cbnz x23, agbp_have_ind2_root
    cbz x21, agbp_hole
    bl afs_alloc_block
    tbnz x0, #63, agbp_done
    mov x23, x0
    str x23, [x19, #0x88]
    ldr w1, [x19, #0x18]
    add w1, w1, #1
    str w1, [x19, #0x18]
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
    b agbp_ind2_root_ready

agbp_have_ind2_root:
    adrp x24, g_afs_ind_scratch
    add x24, x24, :lo12:g_afs_ind_scratch
    mov x0, x23
    mov x1, x24
    bl afs_read_fs_block
    cmp x0, #8
    b.ne agbp_eio

agbp_ind2_root_ready:
    lsr x9, x22, #9
    ldr x23, [x24, x9, lsl #3]
    cbnz x23, agbp_have_ind2_sub
    cbz x21, agbp_hole
    bl afs_alloc_block
    tbnz x0, #63, agbp_done
    mov x23, x0
    lsr x9, x22, #9
    str x23, [x24, x9, lsl #3]
    ldr x0, [x19, #0x88]
    mov x1, x24
    bl afs_write_fs_block
    cmp x0, #8
    b.ne agbp_eio
    ldr w1, [x19, #0x18]
    add w1, w1, #1
    str w1, [x19, #0x18]
    adrp x24, g_afs_ind_scratch
    add x24, x24, :lo12:g_afs_ind_scratch
    add x24, x24, #AINAFS_BLOCK_SIZE
    mov x0, x24
    mov x1, #AINAFS_BLOCK_SIZE
    bl memzero
    mov x0, x23
    mov x1, x24
    bl afs_write_fs_block
    cmp x0, #8
    b.ne agbp_eio
    b agbp_ind2_sub_ready

agbp_have_ind2_sub:
    adrp x24, g_afs_ind_scratch
    add x24, x24, :lo12:g_afs_ind_scratch
    add x24, x24, #AINAFS_BLOCK_SIZE
    mov x0, x23
    mov x1, x24
    bl afs_read_fs_block
    cmp x0, #8
    b.ne agbp_eio

agbp_ind2_sub_ready:
    and x9, x22, #511
    ldr x0, [x24, x9, lsl #3]
    cbnz x0, agbp_done
    cbz x21, agbp_hole
    bl afs_alloc_block
    tbnz x0, #63, agbp_done
    mov x22, x0
    sub x9, x20, #AINAFS_DIRECT_BLOCKS
    sub x9, x9, #AINAFS_INDIRECT_PER_BLOCK
    and x9, x9, #511
    str x22, [x24, x9, lsl #3]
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
    and x10, x20, #0xFFF
    add x0, x26, x10
    add x1, x21, x27
    mov x2, x28
    bl memcpy

    // File contents are written before their inode/indirect metadata. Keep
    // the payload out of the one-block metadata journal; the metadata commit
    // below flushes this ordered data write first.
    mov x0, x25
    mov x1, x26
    bl afs_write_fs_block_raw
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
// ------------------------------------------------------------
// Helper + FS routines restored (were dropped in the 91b33c7 rewrite).
// Recovered from 01e45b5: afs_alloc_inode, afs_add_dir_entry, memzero,
// memcpy, memcmp, afs_unlink, afs_rename, afs_crc32.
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
    cbz x0, add_dir_free_slot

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

add_dir_free_slot:
    // A tombstone (inode 0, name_len > 0) may only be reused when the new
    // entry has the same aligned size: readdir walks entries by their own
    // name_len, so a longer entry would overwrite the next record and a
    // shorter one would leave a phantom entry behind.
    add x0, x29, x30
    add x0, x0, #8
    ldrb w0, [x0]                    // tombstone name_len (0 = virgin tail)
    cbz w0, add_dir_found_space
    add x1, x0, #12
    add x1, x1, #3
    and x1, x1, #-4                  // old entry size
    add x2, x21, #12
    add x2, x2, #3
    and x2, x2, #-4                  // new entry size
    cmp x2, x1
    b.ne add_dir_skip_tombstone
    b add_dir_found_space
add_dir_skip_tombstone:
    add x30, x30, x1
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


// ------------------------------------------------------------
// Additional FS routines restored from 01e45b5:
// afs_remove_dir_entry, afs_free_inode_blocks.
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

