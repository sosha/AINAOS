# AINA-FS — On-disk filesystem format

Status: core implementation in `fs/ainafs/ainafs.S` (issue #34, partial).

## Design goals

- Simple enough to implement in AArch64 assembly
- 4 KiB blocks, 256-byte inodes
- Direct + single/double/triple indirect blocks
- No journal (optional later)
- CRC32 on superblock (planned)

## On-disk layout

```
+------------------+
| Superblock (0)   |  4 KiB
+------------------+
| Inode table      |  N blocks (configurable)
+------------------+
| Block bitmap     |  M blocks (1 bit per data block)
+------------------+
| Data blocks      |  remaining space
+------------------+
```

All multi-byte values are **little-endian**.

### Superblock (block 0)

| Offset | Size | Field | Description |
|---|---|---|---|
| 0x000 | 4 | magic | `0x41494E41` ("AINA") |
| 0x004 | 4 | version | `1` |
| 0x008 | 4 | block_size | `4096` |
| 0x00C | 4 | flags | `0` = clean, `1` = dirty |
| 0x010 | 8 | total_blocks | Total filesystem blocks |
| 0x018 | 8 | inode_table_lba | LBA of inode table start |
| 0x020 | 4 | inode_count | Number of inodes |
| 0x024 | 4 | inode_size | `256` |
| 0x028 | 8 | block_bitmap_lba | LBA of block bitmap |
| 0x030 | 4 | block_bitmap_blocks | Blocks used by bitmap |
| 0x034 | 8 | root_inode | Root directory inode (always 2) |
| 0x03C | 4 | crc32 | CRC32 of superblock (excl. this field) |
| 0x040 | … | reserved | Zeroed to 4096 |

### Inode (256 bytes)

| Offset | Size | Field | Description |
|---|---|---|---|
| 0x00 | 2 | mode | File type + permissions |
| 0x02 | 2 | uid | Owner UID |
| 0x04 | 4 | size | File size in bytes |
| 0x08 | 4 | atime | Access time (Unix timestamp) |
| 0x0C | 4 | mtime | Modification time |
| 0x10 | 4 | ctime | Creation/change time |
| 0x14 | 4 | links | Hard link count |
| 0x18 | 4 | blocks | Blocks allocated |
| 0x1C | 4 | flags | `0`=file, `1`=dir, `2`=symlink |
| 0x20 | 96 | direct[12] | Direct block LBAs (8 bytes each) |
| 0x80 | 8 | indirect1 | Single indirect block LBA |
| 0x88 | 8 | indirect2 | Double indirect block LBA |
| 0x90 | 8 | indirect3 | Triple indirect block LBA |
| 0x98 | … | reserved | Zeroed to 256 |

**File type bits (mode & 0xF000):**
- `0x8000` = regular file (IFREG)
- `0x4000` = directory (IFDIR)
- `0xA000` = symlink (IFLNK)

### Directory entry (variable, packed in data blocks)

| Offset | Size | Field |
|---|---|---|
| 0 | 8 | inode number |
| 8 | 1 | name_len (0 = end of directory) |
| 9 | 1 | file_type (1=file, 2=dir, 3=symlink) |
| 10 | 2 | reserved |
| 12 | name_len | name (not NUL-terminated) |

Entries are 4-byte aligned: next entry at `offset + 12 + name_len` rounded up to 4.

### Block bitmap

1 bit per data block (0 = free, 1 = used). Starts at `block_bitmap_lba`, occupies `block_bitmap_blocks` blocks.

Bits per bitmap block = `4096 × 8 = 32768`.

## Block mapping

- **Direct**: 12 blocks (0–11) → 48 KiB
- **Single indirect**: 512 blocks → 2 MiB
- **Double indirect**: 512² blocks → 1 GiB
- **Triple indirect**: 512³ blocks → 512 GiB

Maximum file size ≈ 512 GiB.

## API (assembly)

| Function | Signature | Description |
|---|---|---|
| `afs_mount(part_lba, part_blocks)` | `x0=0 ok, <0 error` | Reads superblock, validates, caches |
| `afs_read_inode(inum, buf)` | `x0=0 ok, <0 error` | Loads inode from table |
| `afs_write_inode(inum, buf)` | `x0=0 ok, <0 error` | Stores inode (read-modify-write) |
| `afs_alloc_block()` | `x0=block LBA, <0 error` | Finds/claims free bit in bitmap |
| `afs_free_block(lba)` | `x0=0 ok, <0 error` | Clears bit in bitmap |
| `afs_lookup(dir_inum, name, len)` | `x0=inode or <0 error` | Directory lookup |
| `afs_create(dir_inum, name, len, mode)` | `x0=new inum or <0 error` | Create file/dir (stub) |
| `afs_read_file(inum, off, buf, len)` | `x0=bytes read or <0 error` | Read via block mapping |
| `afs_get_block_lba(inum, log_blk)` | `x0=phys LBA or 0` | Resolves logical→physical |

## Error codes

| Code | Value | Meaning |
|---|---|---|
| ENOENT | -2 | No such file/inode |
| EIO | -5 | I/O error |
| ENOSPC | -28 | No space left |
| EEXIST | -17 | File exists |
| ENOTDIR | -20 | Not a directory |
| EISDIR | -21 | Is a directory |
| EINVAL | -22 | Invalid argument |

## mkfs tool (planned)

Host-side Python tool to create a formatted image:
```bash
python3 tools/mkfs_aina.py --blocks 131072 --inodes 8192 --out fs.img
```

## Testing

On MT6795 hardware:
```
make PLATFORM=mt6795 build
# Flash, boot
# UART: "AFS: mounted OK" if partition has valid superblock
```

QEMU: AINA-FS excluded from virt build (no eMMC). Use `make test` for core tests.

## Next steps

- [ ] Complete `afs_create` (allocate inode, write directory entry)
- [ ] Implement `afs_write_file` (allocate blocks, write data)
- [ ] Add `afs_unlink` / `afs_rename`
- [ ] CRC32 superblock validation
- [ ] `tools/mkfs_aina.py` host tool
- [ ] GPT partition detection → auto-mount `cache` or `userdata`