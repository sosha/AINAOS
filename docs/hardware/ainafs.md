# AINA-FS — On-disk filesystem format

Status: implemented in `fs/ainafs/ainafs.S` (issue #34). The full write
path — create, write/read with direct + single/double/triple-indirect
allocation, unlink (tree free), rename — is complete and covered by the
QEMU RAM-stub self-test (`tests/unit/test_ainafs_write.sh`, cases 0–10).
SYS_AINA_MOUNT (19, #53) mounts the "cache" partition from EL0 init, and
SYS_AINA_OPEN/READ/WRITE/CLOSE/LSEEK/FSTAT/UNLINK/MKDIR/RENAME/READDIR
(20–26, 29–31, #53/#35)
give EL0 processes file fds and directory operations (init reads and parses
`/init.conf`; verified by `tests/unit/test_ainafs_syscall.sh` — svc-d exercises
`mkdir` and `rename` end-to-end).
On-device eMMC mount/write/reboot-persistence proof on MT6795 hardware is
still pending. See [Integration status](#integration-status-and-limitations).
AINA-FS v2 adds a two-block metadata redo journal and ordered writes. Its
recovery contract and limitations are documented in
[`ainafs-recovery.md`](ainafs-recovery.md). Both versions remain plaintext.

## Design goals

- Simple enough to implement in AArch64 assembly
- 4 KiB blocks, 256-byte inodes
- Direct + single/double/triple indirect blocks
- v2 reserves two tail blocks for one metadata redo record; v1 is non-journaled
- CRC32 on superblock (implemented, validated at mount)

## Critical addressing rule

**All on-disk pointers are 4 KiB FS-block indices relative to the
partition start** — superblock fields (`inode_table_lba`,
`block_bitmap_lba`), inode `direct[]`/`indirect1..3` entries, and bitmap
bit positions alike. The `_lba` field names are historical; they do
**not** hold 512-byte sector numbers.

The MMC driver (`mmc_read_block`/`mmc_write_block`) takes 512-byte sector
LBAs. Every FS-block transfer MUST go through the helpers
`afs_read_fs_block`/`afs_write_fs_block`, which translate:

```
sector = g_fs_superblock_lba + fsblk * 8        (count = 8 sectors)
```

`g_fs_superblock_lba` is the only sector-denominated value in the
filesystem: the partition base (in sectors) passed as `x0` to
`afs_mount`. Passing an FS-block index straight to the MMC driver reads
or writes 512 bytes at the wrong sector — this was the root cause of the
original #34 write-path failures.

## On-disk layout

```
+------------------+
| Superblock (0)   |  4 KiB         (FS block 0)
+------------------+
| Inode table      |  N blocks (configurable; mkfs starts it at block 1)
+------------------+
| Block bitmap     |  M blocks (1 bit per FS block)
+------------------+
| Data blocks      |  remaining space before journal (v2)
| Journal (v2)     |  2 blocks at filesystem tail
+------------------+
```

All multi-byte values are **little-endian**. `mkfs_aina.py` marks the
superblock, inode-table, and bitmap blocks used in the bitmap; all data
blocks start free.

### Superblock (block 0)

| Offset | Size | Field | Description |
|---|---|---|---|
| 0x000 | 4 | magic | `0x41494E41` ("AINA") |
| 0x004 | 4 | version | `1` (legacy) or `2` (journaled) |
| 0x008 | 4 | block_size | `4096` |
| 0x00C | 4 | flags | `0` = clean, `1` = dirty (defined; not yet maintained by the mount/write paths) |
| 0x010 | 8 | total_blocks | Total filesystem blocks (4 KiB units) |
| 0x018 | 8 | inode_table_lba | FS-block index of inode table start |
| 0x020 | 4 | inode_count | Number of inodes |
| 0x024 | 4 | inode_size | `256` |
| 0x028 | 8 | block_bitmap_lba | FS-block index of block bitmap |
| 0x030 | 4 | block_bitmap_blocks | Blocks used by bitmap |
| 0x034 | 8 | root_inode | Root directory inode (always 2) |
| 0x03C | 4 | crc32 | CRC-32/ISO-HDLC of superblock bytes `[0x000, 0x03C)` (60 bytes, excluding this field) |
| 0x040 | … | reserved | Zeroed to 4096 (not covered by the CRC) |

`afs_mount` validates magic, supported version, `block_size == 4096`, and
the CRC32 before caching any field; any mismatch returns `-EINVAL`. For v2,
the final two blocks are excluded from allocation and journal replay runs
before the mount is exposed to callers.

### Inode table

16 inodes per block. Inode *N* lives at slot *N*: block
`inode_table_lba + N/16`, byte offset `(N % 16) * 256` within it.
Slot 0 is invalid, slot 1 is reserved, slot 2 is the root directory.
`afs_alloc_inode` scans from slot 3 for the first inode with `mode == 0`.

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
| 0x18 | 4 | blocks | Blocks allocated (maintained as `ceil(size/4096)` on write) |
| 0x1C | 4 | flags | `0`=file, `1`=dir, `2`=symlink (kernel compares the low 16 bits) |
| 0x20 | 96 | direct[12] | Direct block pointers (8-byte FS-block indices, 0 = hole) |
| 0x80 | 8 | indirect1 | Single indirect block (FS-block index) |
| 0x88 | 8 | indirect2 | Double indirect block (FS-block index) |
| 0x90 | 8 | indirect3 | Triple indirect block (FS-block index) |
| 0x98 | … | reserved | Zeroed to 256 |

**File type bits (mode & 0xF000):**
- `0x8000` = regular file (IFREG)
- `0x4000` = directory (IFDIR)
- `0xA000` = symlink (IFLNK) — format/flag exist, but `afs_create` only
  accepts IFREG/IFDIR

`afs_create` initializes a new inode with `size=0`, `links=1`, `uid=0`,
timestamps `0` (no RTC hookup yet), and `flags` derived from the mode.

### Directory entry (variable, packed in data blocks)

| Offset | Size | Field |
|---|---|---|
| 0 | 8 | inode number |
| 8 | 1 | name_len (0 = end of directory) |
| 9 | 1 | file_type (1=file, 2=dir, 3=symlink) |
| 10 | 2 | reserved |
| 12 | name_len | name (not NUL-terminated) |

Entries are 4-byte aligned: next entry at `offset + 12 + name_len`
rounded up to 4. `afs_lookup` scans stop at an entry with `name_len == 0`
(end of entries in the block) but *skip* tombstones — entries whose inode
field was cleared by `afs_remove_dir_entry` while `name_len > 0` remains —
so entries appended after a removed one stay findable (this is what makes
runtime `rename` work: the new entry lands after the tombstone).
`afs_add_dir_entry` reuses the first `inode == 0` slot (tombstone or
never-used) it finds. `afs_remove_dir_entry` clears the inode field in
place (no compaction). Directory-entry operations (`afs_lookup`,
`afs_add_dir_entry`, `afs_remove_dir_entry`) scan/create only within the
directory's 12 direct blocks (48 KiB); indirect growth of directories is
not implemented.

### Block bitmap

1 bit per FS block (absolute block number, 0 = free, 1 = used), LSB first
within each byte. Starts at `block_bitmap_lba`, occupies
`block_bitmap_blocks` blocks.

Bits per bitmap block = `4096 × 8 = 32768`.

## Block mapping

Logical block → physical FS block:

- **Direct** (logical 0–11): 12 blocks → 48 KiB
- **Single indirect** (12–523): `indirect1[i]` → 512 blocks → 2 MiB
- **Double indirect** (524–262667): `indirect2[i2][i1]` → 512² blocks → 1 GiB
- **Triple indirect** (262668–…): `indirect3[i3][i2][i1]` → 512³ blocks → 512 GiB

Maximum file size ≈ 512 GiB (volume size limits it in practice).

**Holes:** an unallocated pointer is 0. `afs_get_block_lba` returns 0 for
both holes and errors (indistinguishable). `afs_read_file` across a hole
fails with `-EIO` (no sparse zero-fill); `afs_write_file` allocates on
demand via `afs_get_or_alloc_block`, creating and zeroing indirect-tree
blocks as needed.

## API (assembly)

AAPCS64: arguments in `x0`–`x5`, result in `x0`. Unless noted, the
result is `0` on success or a negative errno (`x0 < 0`).

| Function | Arguments | Result | Description |
|---|---|---|---|
| `afs_read_fs_block(fsblk, dst)` | `x0`=FS block, `x1`=buf | sectors (8) or `<0` | Read one 4 KiB FS block (sector translation) |
| `afs_write_fs_block(fsblk, src)` | `x0`=FS block, `x1`=buf | sectors (8) or `<0` | Write one 4 KiB FS block |
| `afs_mount(part_sector_lba, part_sector_count)` | `x0`=partition base (sectors), `x1`=partition length (sectors) | `0` or `-EINVAL`/`-EIO` | Validate superblock, CRC32, inode/bitmap geometry and filesystem extent against partition; publish cached fields only on success |
| `afs_read_inode(inum, buf)` | `x0`=inode, `x1`=256 B buf | `0` or `<0` | Load inode from table |
| `afs_write_inode(inum, buf)` | `x0`=inode, `x1`=256 B buf | `0` or `<0` | Store inode (read-modify-write of its block) |
| `afs_alloc_inode()` | — | inode ≥ 3 or `-ENOSPC` | First slot with `mode == 0` (scan from 3) |
| `afs_alloc_block()` | — | FS block or `-ENOSPC` | First free bitmap bit; marks it used |
| `afs_free_block(fsblk)` | `x0`=FS block | `0` or `<0` | Clear bitmap bit |
| `afs_lookup(dir, name, len)` | `x0`=dir inum, `x1`=name, `x2`=len | inode or `-ENOENT`/`-ENOTDIR` | Directory lookup (direct blocks only); skips tombstone entries (inode 0, name_len > 0) left by unlink/rename |
| `afs_create(dir, name, len, mode)` | `x0`–`x3` | new inode or `-EEXIST`; name must be 1–255 bytes, mode IFREG/IFDIR | Allocate inode, initialize it, add directory entry |
| `afs_add_dir_entry(parent, name, len, child)` | `x0`–`x3` | `0` or `<0` | Append entry; allocates a new direct block if the directory is full; persists parent inode |
| `afs_remove_dir_entry(parent, name, len)` | `x0`–`x2` | `0` or `-ENOENT` | Clear the entry's inode field in place |
| `afs_read_file(inum, off, buf, len)` | `x0`–`x3` | bytes read (clamped to size, 0 at EOF) or `-EIO` | Read via block mapping; hole → `-EIO` |
| `afs_write_file(inum, off, buf, len)` | `x0`–`x3` | bytes written or `-EISDIR`/`-ENOSPC`/`-EIO` | Write via block mapping, allocating as needed; partial blocks are read-modify-written; regular files only; grows `size`/`blocks` |
| `afs_get_block_lba(inum, logical)` | `x0`, `x1` | FS block or `0` | Resolve logical→physical (0 = hole or error) |
| `afs_get_or_alloc_block(inum, logical)` | `x0`, `x1` | FS block or `<0` | Like above, but allocates data + indirect-tree blocks as needed |
| `afs_unlink(dir, name, len)` | `x0`–`x2` | `0` or `<0` | Remove entry, decrement links; at 0 links frees the whole block tree and clears the inode |
| `afs_free_inode_blocks(inum)` | `x0`=inode | `0` (best-effort) | Free direct + ind1 + ind2 + ind3 trees (uses `g_afs_ind_scratch`) |
| `afs_rename(old_dir, old_name, old_len, new_dir, new_name, new_len)` | `x0`–`x5` | `0` or `-EEXIST`/`-ENOENT`/`<0` | Add new entry, remove old; link count unchanged for same- and cross-directory moves (add/remove do not adjust links) |
| `afs_crc32(seed, data, len)` | `x0`=seed, `x1`=data, `x2`=len | updated CRC | CRC-32/ISO-HDLC (poly `0xEDB88320`, reflected); seed `0xFFFFFFFF`, caller final-XORs |
| `memcpy(dst, src, len)` / `memcmp(a, b, len)` / `memzero(dst, len)` | `x0`–`x2` | dst / 0-if-equal / dst | Local string helpers exported by this file |

`afs_mount` reads `total_blocks` from the superblock and rejects it if it
exceeds the caller-supplied partition length (8 sectors per 4 KiB FS block).
It also validates the inode-table and bitmap extents before publishing the
mount. `afs_read_fs_block` and `afs_write_fs_block` reject block indices at
or beyond `g_fs_total_blocks` before issuing MMC I/O.

Cached globals: `g_fs_mounted`, `g_fs_superblock_lba` (sectors — the
only sector-denominated value), `g_fs_total_blocks`,
`g_fs_inode_table_lba` (FS block), `g_fs_inode_count`,
`g_fs_block_bitmap_lba` (FS block), `g_fs_block_bitmap_blocks`,
`g_fs_root_inode`, and `g_afs_ind_scratch` (3 × 4 KiB scratch for the
ind2/ind3 free walks).

## Error codes

| Code | Value | Meaning |
|---|---|---|
| ENOENT | -2 | No such file/inode |
| EIO | -5 | I/O error |
| EEXIST | -17 | File exists |
| ENOTDIR | -20 | Not a directory |
| EISDIR | -21 | Is a directory (returned for any non-regular file on write) |
| EINVAL | -22 | Invalid argument (bad superblock, unmounted, bad name/mode) |
| ENOSPC | -28 | No space left (inode table, bitmap, or directory blocks full) |

## Host tools

```bash
# mkfs: create a formatted image (--blocks XOR --size; --inodes default 8192)
python3 tools/mkfs_aina.py --blocks 131072 --inodes 8192 --out fs.img
python3 tools/mkfs_aina.py --size 512M --inodes 8192 --out fs.img

# ainafs.py (#107): unified image toolset — mkfs/ls/stat/mkdir/write/cat/rm
python3 tools/ainafs.py ls fs.img /
python3 tools/ainafs.py write fs.img hello.txt /hello.txt
```

`mkfs_aina.py` layout: superblock at block 0, inode table at block 1,
bitmap after the inode table, data blocks after the bitmap; root inode 2
is created and metadata blocks are marked used in the bitmap.

## Integration status and limitations

- **Build inclusion:** `fs/ainafs/ainafs.S` is linked into MT6795 builds
  only (filtered out of normal QEMU/virt builds); the `afsselfelf`
  target re-includes it for the self-test. `test_ainafs_write.sh`
  verifies the symbols (`afs_read_fs_block`, `afs_write_fs_block`,
  `afs_alloc_block`, `afs_free_block`) are present in the MT6795 ELF.
- **No boot-time mount:** nothing in production boot calls `afs_mount`
  directly (only `afs_write_selftest` does, plus the `SYS_AINA_MOUNT`
  syscall path below). The GPT parser (`kernel/gpt.S`) exists and is used
  by the mount syscall.
- **FS syscall surface:** `SYS_AINA_MOUNT` (19) mounts AINA-FS from the
  "cache" partition (PID 1 only, idempotent); `SYS_AINA_OPEN` /
  `SYS_AINA_READ` / `SYS_AINA_WRITE` / `SYS_AINA_CLOSE` / `SYS_AINA_LSEEK` /
  `SYS_AINA_FSTAT` / `SYS_AINA_UNLINK` (20–26) provide owner-checked fds
  with per-fd positions, root-relative path walking, `O_CREAT` (final
  component), `O_TRUNC`, seek, fstat (inode/size/mode/flags) and unlink
  (directories rejected with `-EISDIR`); `SYS_AINA_MKDIR` (29) creates a
  directory (with `.`/`..` entries) and `SYS_AINA_RENAME` (30) moves files
  and directories without overwriting an existing destination (`-EEXIST`;
  moving a directory into itself is `-EINVAL`); `SYS_AINA_READDIR` (31, #35)
  enumerates a directory into 64-byte records (name[56] NUL-padded, inode
  u32, type u32) via `afs_read_dir`, skipping tombstones and `.`/`..`; it
  returns bytes written (partial when the caller's buffer fills) and
  `-ENOTDIR` for non-directories. The EL0 shell's FS commands (`mount`,
  `ls`, `cat`, `stat`, `rm`, `mkdir`, `write`, #35) are built on this
  surface. PID 1 (`user/init`, #53) mounts
  at startup, reads `/init.conf` and parses its `service <name>` lines
  into the service table (compiled-in fallback when unavailable/empty);
  service `svc-d` proves the write/fstat/lseek/unlink path end-to-end.
  `SYS_MOUNT` (18) remains a `-ENODEV` stub. Stat-by-path is
  open+fstat+close. Builds without `ainafs.S` linked return `-ENODEV`
  from 19–26 and 29–31. Per-task kernel stacks
  are 32 KiB because the helpers nest 4 KiB buffers on the caller's stack.
- **Directories** are limited to 12 direct blocks (48 KiB of entries);
  entry scans stop at the first empty slot.
- **Sparse reads** fail with `-EIO` instead of returning zeroes.
- **Metadata:** timestamps and uid are written as 0; symlinks cannot be
  created (`afs_create` rejects IFLNK); the superblock dirty flag is
  defined but not maintained; the mount CRC covers only the first
  60 bytes of the superblock.
- **Stack:** helpers allocate 4 KiB block buffers on the stack (nested).
  The `AFS_SELFTEST`/`FSRAM_SELFTEST` boot stack is 64 KiB for this
  reason (default is 4 KiB); per-task kernel stacks are 32 KiB.

## Testing

QEMU self-test (primary; part of `make test`):

```bash
python3 tools/mkfs_aina.py --blocks 2048 --inodes 512 --out /tmp/fs.img
make afsselfelf
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device loader,file=/tmp/fs.img,addr=0x46000000 \
    -nographic -nic none -kernel build/ainaos.afsself.elf
# …or simply: make test   (runs tests/unit/test_ainafs_write.sh)
```

`afs_write_selftest` (under `-DAFS_SELFTEST`; `boot/start.S` points the
RAM MMC stub at the harness-loaded image at `0x46000000`) mounts the
2048-block image and runs cases 0–10: mount, create, write-direct,
write-ind1, write-ind2, overwrite-head (partial-block read-modify-write),
read-direct, read-ind1, read-ind2, unlink (+ `ENOENT` lookup check),
reuse-ind2 — ending in `AFS-SELFTEST: PASS`. Note the QEMU stub is RAM:
this proves the on-disk format logic and process-level (host-image)
persistence, not real eMMC behaviour.

EL0 syscall surface (primary for #53; part of `make test`):
`tests/unit/test_ainafs_syscall.sh` builds `make initfself`
(`-DINIT_SELFTEST -DFSRAM_SELFTEST`, `ainafs.S` linked), populates a RAM
FS image host-side (`tools/ainafs.py write` → `/init.conf` with
`service worker-d/a/b/c` lines), and verifies EL0 init mounts,
opens/reads/closes `/init.conf`, logs it, parses the four service lines
(first spawned service is file-driven `worker-d`, proving the parsed
table rather than the compiled-in fallback), svc-d
creates/truncates/writes/readbacks a probe file, fstats it, seeks to its
tail and re-reads, unlinks it (reopen → `-ENOENT`), and supervision still
completes.

Hardware (MT6795): **pending**. Flash `boot` only (never `preloader`),
mount/write on real eMMC, reboot, and verify the data survives. No
on-device success is claimed yet.

## Next steps

- [x] Complete `afs_create` (allocate inode, write directory entry)
- [x] Implement `afs_write_file` (allocate blocks, write data)
- [x] `afs_unlink` / `afs_rename` / `afs_free_inode_blocks`
- [x] CRC32 superblock validation
- [x] `tools/mkfs_aina.py` host tool (+ `tools/ainafs.py`, #107)
- [x] `SYS_AINA_MOUNT` (19): EL0 mount from "cache" partition (#53)
- [x] FS open/read/write/close/lseek/fstat/unlink syscalls (20–26): init
      mounts, reads and parses `/init.conf` into its service table;
      svc-d write/readback/fstat/seek/unlink probe (`make initfself`, #53)
- [x] `SYS_AINA_MKDIR` (29) / `SYS_AINA_RENAME` (30) + 8 KiB `/init.conf`
      read cap: runtime-created directories carry `.`/`..`, rename uses
      tombstone-skipping lookup (#53)
- [ ] Boot-time GPT partition detection → `afs_mount` (cache/userdata) in
      production boot path (currently only via syscall)
- [x] `SYS_AINA_READDIR` (31) + `afs_read_dir` and EL0 shell FS commands
      `mount`/`ls`/`cat`/`stat`/`rm`/`mkdir`/`write` (#35)
- [ ] Load distinct service binaries by path
      (exec-from-AINA-FS) instead of one embedded svc image
- [ ] On-device MT6795 eMMC mount/write/reboot-persistence proof
- [ ] Directory indirect growth beyond 12 direct blocks; sparse-read
      zero-fill; real timestamps
