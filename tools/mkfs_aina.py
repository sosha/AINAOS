#!/usr/bin/env python3
"""
mkfs_aina.py — Create an AINA-FS filesystem image.

Usage:
    python3 mkfs_aina.py --blocks 131072 --inodes 8192 --out fs.img
    python3 mkfs_aina.py --size 512M --inodes 8192 --out fs.img

The v2 image contains:
  - Superblock (block 0, 4 KiB)
  - Inode table (configurable, starts at block 1)
  - Block bitmap (covers all data blocks)
  - Two-block metadata redo journal at the end of the filesystem
  - Data blocks (remaining space)

On-disk format (little-endian):
  Superblock (block 0):
    0x000  u32  magic          0x41494E41 ("AINA")
    0x004  u32  version        2 (v1 remains mountable without journaling)
    0x008  u32  block_size     4096
    0x00C  u32  flags          0 (clean)
    0x010  u64  total_blocks   total filesystem blocks
    0x018  u64  inode_table_lba   start LBA of inode table
    0x020  u32  inode_count    number of inodes
    0x024  u32  inode_size     256
    0x028  u64  block_bitmap_lba  start LBA of block bitmap
    0x030  u32  block_bitmap_blocks  blocks occupied by bitmap
    0x034  u64  root_inode     2
    0x03C  u32  crc32          CRC32 of superblock[0:0x3C]
    0x040  ...  reserved/padding to 4096

  Inode (256 bytes):
    0x00  u16  mode
    0x02  u16  uid
    0x04  u32  size
    0x08  u32  atime
    0x0C  u32  mtime
    0x10  u32  ctime
    0x14  u32  links
    0x18  u32  blocks
    0x1C  u32  flags
    0x20  u64  direct[12]
    0x80  u64  indirect1
    0x88  u64  indirect2
    0x90  u64  indirect3
    0x98  ...  padding to 256

  Directory entry (packed):
    u64  inode
    u8   name_len
    u8   file_type
    u16  reserved
    char name[name_len]

  Block bitmap: 1 bit per block, LSB first
"""

import argparse
import os
import struct
import zlib
import sys

MAGIC = 0x41494E41  # "AINA"
VERSION = 2
BLOCK_SIZE = 4096
INODE_SIZE = 256
INODES_PER_BLOCK = BLOCK_SIZE // INODE_SIZE  # 16
DIRECT_BLOCKS = 12
INDIRECT_PER_BLOCK = BLOCK_SIZE // 8  # 512

# Inode mode flags
IFMT = 0xF000
IFREG = 0x8000
IFDIR = 0x4000
IFLNK = 0xA000

# Inode flags
IFLAG_REG = 0
IFLAG_DIR = 1
IFLAG_LNK = 2

# File types for directory entries
FT_REG = 1
FT_DIR = 2
FT_LNK = 3

# Superblock layout
SB_MAGIC = 0x000
SB_VERSION = 0x004
SB_BLOCK_SIZE = 0x008
SB_FLAGS = 0x00C
SB_TOTAL_BLOCKS = 0x010
SB_INODE_TABLE_LBA = 0x018
SB_INODE_COUNT = 0x020
SB_INODE_SIZE = 0x024
SB_BLOCK_BITMAP_LBA = 0x028
SB_BLOCK_BITMAP_BLOCKS = 0x030
SB_ROOT_INODE = 0x034
SB_CRC32 = 0x03C
SB_SIZE = 0x040  # 64 bytes used, rest padding to 4096

# Inode layout
IN_MODE = 0x00
IN_UID = 0x02
IN_SIZE = 0x04
IN_ATIME = 0x08
IN_MTIME = 0x0C
IN_CTIME = 0x10
IN_LINKS = 0x14
IN_BLOCKS = 0x18
IN_FLAGS = 0x1C
IN_DIRECT = 0x20
IN_INDIRECT1 = 0x80
IN_INDIRECT2 = 0x88
IN_INDIRECT3 = 0x90

# Directory entry layout
DIR_INODE = 0
DIR_NAME_LEN = 8
DIR_FILE_TYPE = 9
DIR_RESERVED = 10
DIR_NAME = 12

# CRC32: ISO-HDLC / ZIP (polynomial 0xEDB88320, reflected, init=0xFFFFFFFF, xorout=0xFFFFFFFF)
CRC32_POLY = 0xEDB88320

def crc32_iso_hdlc(data: bytes) -> int:
    """Compute CRC-32/ISO-HDLC (zlib.crc32 compatible)."""
    return zlib.crc32(data) & 0xFFFFFFFF

def parse_size(s: str) -> int:
    """Parse size string like '512M', '1G', '1024K'."""
    s = s.strip().upper()
    mult = 1
    if s.endswith('K'):
        mult = 1024
        s = s[:-1]
    elif s.endswith('M'):
        mult = 1024 * 1024
        s = s[:-1]
    elif s.endswith('G'):
        mult = 1024 * 1024 * 1024
        s = s[:-1]
    return int(s) * mult

def align_up(x: int, align: int) -> int:
    return (x + align - 1) & ~(align - 1)

def main():
    ap = argparse.ArgumentParser(description="Create AINA-FS filesystem image")
    ap.add_argument("--blocks", type=lambda s: int(s, 0), help="Total filesystem blocks (4 KiB each)")
    ap.add_argument("--size", help="Total filesystem size (e.g., 512M, 1G)")
    ap.add_argument("--inodes", type=int, default=8192, help="Number of inodes (default: 8192)")
    ap.add_argument("--out", required=True, help="Output image file")
    ap.add_argument("--label", default="AINA-FS", help="Volume label (unused)")
    args = ap.parse_args()

    if args.blocks is None and args.size is None:
        ap.error("Either --blocks or --size is required")
    if args.blocks is not None and args.size is not None:
        ap.error("Only one of --blocks or --size may be specified")

    if args.size:
        total_bytes = parse_size(args.size)
        total_blocks = total_bytes // BLOCK_SIZE
    else:
        total_blocks = args.blocks

    journal_blocks = 2
    if total_blocks < 100 + journal_blocks:
        ap.error("Filesystem too small (minimum ~102 blocks including journal)")

    inode_count = args.inodes
    if inode_count < 16:
        ap.error("Inode count too small (minimum 16)")

    # Calculate layout
    # Block 0: superblock
    # Block 1...: inode table
    inode_table_blocks = align_up(inode_count, INODES_PER_BLOCK) // INODES_PER_BLOCK
    inode_table_lba = 1

    # Block bitmap: 1 bit per block, starting after inode table
    # Need to know total blocks to size bitmap, but bitmap itself takes blocks
    # Iterate to find fixed point
    # blocks_for_bitmap = ceil(total_blocks / (BLOCK_SIZE * 8))
    # But total_blocks includes bitmap blocks, so:
    # Let data_blocks = total_blocks - 1 (superblock) - inode_table_blocks - bitmap_blocks
    # And bitmap_blocks = ceil(total_blocks / 32768)
    # This is circular; approximate:
    blocks_for_bitmap = align_up(total_blocks, 32768) // 32768
    # Refine
    for _ in range(5):
        data_blocks = total_blocks - 1 - inode_table_blocks - blocks_for_bitmap
        blocks_for_bitmap = align_up(data_blocks + blocks_for_bitmap, 32768) // 32768

    block_bitmap_lba = 1 + inode_table_blocks
    block_bitmap_blocks = blocks_for_bitmap

    # First data block and reserved v2 journal tail.
    first_data_lba = block_bitmap_lba + block_bitmap_blocks
    journal_start = total_blocks - journal_blocks

    # Verify we have enough space
    if first_data_lba >= journal_start:
        raise SystemExit("Layout error: no space for data blocks")

    print(f"Creating AINA-FS image: {args.out}")
    print(f"  Total blocks:     {total_blocks} ({total_blocks * BLOCK_SIZE // (1024*1024)} MiB)")
    print(f"  Inodes:           {inode_count} ({inode_table_blocks} blocks)")
    print(f"  Inode table LBA:  {inode_table_lba}")
    print(f"  Bitmap LBA:       {block_bitmap_lba} ({block_bitmap_blocks} blocks)")
    print(f"  First data LBA:   {first_data_lba}")
    print(f"  Data blocks:      {journal_start - first_data_lba}")
    print(f"  Journal:          {journal_start} ({journal_blocks} blocks)")

    # Create image
    image = bytearray(total_blocks * BLOCK_SIZE)

    # --- Superblock (block 0) ---
    sb = bytearray(BLOCK_SIZE)
    struct.pack_into("<I", sb, SB_MAGIC, MAGIC)
    struct.pack_into("<I", sb, SB_VERSION, VERSION)
    struct.pack_into("<I", sb, SB_BLOCK_SIZE, BLOCK_SIZE)
    struct.pack_into("<I", sb, SB_FLAGS, 0)  # clean
    struct.pack_into("<Q", sb, SB_TOTAL_BLOCKS, total_blocks)
    struct.pack_into("<Q", sb, SB_INODE_TABLE_LBA, inode_table_lba)
    struct.pack_into("<I", sb, SB_INODE_COUNT, inode_count)
    struct.pack_into("<I", sb, SB_INODE_SIZE, INODE_SIZE)
    struct.pack_into("<Q", sb, SB_BLOCK_BITMAP_LBA, block_bitmap_lba)
    struct.pack_into("<I", sb, SB_BLOCK_BITMAP_BLOCKS, block_bitmap_blocks)
    struct.pack_into("<Q", sb, SB_ROOT_INODE, 2)

    # CRC32 of superblock excluding crc32 field (first 0x3C bytes)
    crc = crc32_iso_hdlc(sb[:SB_CRC32])
    struct.pack_into("<I", sb, SB_CRC32, crc)

    # Copy to image
    image[0:BLOCK_SIZE] = sb

    # --- Inode table (blocks 1 to inode_table_lba + inode_table_blocks - 1) ---
    # Inode 0: unused (all zeros)
    # Inode 1: reserved (all zeros)
    # Inode 2: root directory
    # Inode 3+: free

    # Initialize inode 2 (root directory)
    inode2 = bytearray(INODE_SIZE)
    struct.pack_into("<H", inode2, IN_MODE, IFDIR | 0o755)
    struct.pack_into("<H", inode2, IN_UID, 0)
    struct.pack_into("<I", inode2, IN_SIZE, 0)  # size will be updated when entries added
    struct.pack_into("<I", inode2, IN_LINKS, 2)  # . and ..
    struct.pack_into("<I", inode2, IN_FLAGS, IFLAG_DIR)

    # Allocate first data block for root directory
    root_block = first_data_lba
    struct.pack_into("<Q", inode2, IN_DIRECT + 0 * 8, root_block)
    struct.pack_into("<I", inode2, IN_BLOCKS, 1)

    # Write inode 2
    inode2_offset = BLOCK_SIZE * inode_table_lba + 2 * INODE_SIZE
    image[inode2_offset:inode2_offset + INODE_SIZE] = inode2

    # --- Block bitmap (mark used blocks) ---
    # Used: superblock(0), inode table, bitmap itself, root directory block
    used_blocks = set()
    used_blocks.add(0)  # superblock
    for i in range(inode_table_blocks):
        used_blocks.add(1 + i)  # inode table
    for i in range(block_bitmap_blocks):
        used_blocks.add(block_bitmap_lba + i)  # bitmap
    for blk in range(journal_start, total_blocks):
        used_blocks.add(blk)  # journal header + data after-image
    used_blocks.add(root_block)  # root dir

    # Build bitmap
    bitmap_bytes = bytearray(block_bitmap_blocks * BLOCK_SIZE)
    for blk in used_blocks:
        if blk < total_blocks:
            byte_idx = blk // 8
            bit_idx = blk % 8
            bitmap_bytes[byte_idx] |= (1 << bit_idx)

    # Copy bitmap to image
    bitmap_offset = block_bitmap_lba * BLOCK_SIZE
    image[bitmap_offset:bitmap_offset + len(bitmap_bytes)] = bitmap_bytes

    # --- Root directory block ---
    # Contains "." and ".." entries
    root_dir = bytearray(BLOCK_SIZE)
    # "." entry
    struct.pack_into("<Q", root_dir, DIR_INODE, 2)
    root_dir[DIR_NAME_LEN] = 1
    root_dir[DIR_FILE_TYPE] = FT_DIR
    root_dir[DIR_NAME] = ord('.')
    # ".." entry (same as . for root)
    entry2_off = align_up(DIR_NAME + 1, 4)
    struct.pack_into("<Q", root_dir, entry2_off + DIR_INODE, 2)
    root_dir[entry2_off + DIR_NAME_LEN] = 2
    root_dir[entry2_off + DIR_FILE_TYPE] = FT_DIR
    root_dir[entry2_off + DIR_NAME] = ord('.')
    root_dir[entry2_off + DIR_NAME + 1] = ord('.')
    # Update root inode size
    root_size = entry2_off + DIR_NAME + 2
    root_size = align_up(root_size, 4)
    struct.pack_into("<I", inode2, IN_SIZE, root_size)
    image[inode2_offset:inode2_offset + INODE_SIZE] = inode2

    # Copy root directory to image
    root_offset = root_block * BLOCK_SIZE
    image[root_offset:root_offset + BLOCK_SIZE] = root_dir

    # --- Write image ---
    with open(args.out, "wb") as f:
        f.write(image)

    print(f"\nCreated {args.out} ({len(image)} bytes)")
    print(f"  Superblock CRC32: 0x{crc:08X}")
    print(f"  Root inode: 2, block: {root_block}")
    print(f"  Ready to mount on MT6795!")

if __name__ == "__main__":
    main()
