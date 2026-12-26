#!/usr/bin/env python3
"""
tools/ainafs.py — Unified AINA-FS host toolset (#107).

Supports:
  mkfs  <img_path> [--blocks N | --size S] [--inodes N]
  ls    <img_path> [path]
  stat  <img_path> <path>
  mkdir <img_path> <path>
  write <img_path> <host_src> <fs_dst>
  cat   <img_path> <fs_src> [host_dst]
  rm    <img_path> <path>
"""

import argparse
import os
import struct
import sys
import zlib

MAGIC = 0x41494E41
VERSION = 2
SUPPORTED_VERSIONS = {1, 2}
BLOCK_SIZE = 4096
INODE_SIZE = 256
INODES_PER_BLOCK = BLOCK_SIZE // INODE_SIZE
DIRECT_BLOCKS = 12
INDIRECT_PER_BLOCK = BLOCK_SIZE // 8
INDIRECT2_PER_BLOCK = INDIRECT_PER_BLOCK * INDIRECT_PER_BLOCK
INDIRECT3_PER_BLOCK = INDIRECT2_PER_BLOCK * INDIRECT_PER_BLOCK

IFMT = 0xF000
IFREG = 0x8000
IFDIR = 0x4000
IFLAG_REG = 0
IFLAG_DIR = 1
FT_REG = 1
FT_DIR = 2

# Superblock offsets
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

# Inode offsets
IN_MODE = 0x00
IN_UID = 0x02
IN_SIZE = 0x04
IN_LINKS = 0x14
IN_BLOCKS = 0x18
IN_FLAGS = 0x1C
IN_DIRECT = 0x20
IN_INDIRECT1 = 0x80
IN_INDIRECT2 = 0x88
IN_INDIRECT3 = 0x90


def align_up(v, a):
    return (v + a - 1) & ~(a - 1)


def parse_size(s):
    units = {"K": 1024, "M": 1024 ** 2, "G": 1024 ** 3}
    up = s.strip().upper()
    if up[-1] in units:
        return int(up[:-1]) * units[up[-1]]
    return int(up, 0)


class AinaFSImage:
    def __init__(self, path, readonly=False):
        self.path = path
        self.readonly = readonly
        with open(path, "rb") as f:
            self.data = bytearray(f.read())
        self._load_superblock()

    def _load_superblock(self):
        if len(self.data) < BLOCK_SIZE:
            raise RuntimeError("image smaller than one block")
        sb = self.data[:BLOCK_SIZE]
        magic, ver, bsz = struct.unpack_from("<III", sb, 0)
        if magic != MAGIC or ver not in SUPPORTED_VERSIONS or bsz != BLOCK_SIZE:
            raise RuntimeError(f"invalid AINA-FS superblock: magic=0x{magic:08x} ver={ver} bsz={bsz}")
        crc_stored = struct.unpack_from("<I", sb, SB_CRC32)[0]
        crc_calc = zlib.crc32(sb[:SB_CRC32]) & 0xFFFFFFFF
        if crc_stored != crc_calc:
            raise RuntimeError(f"superblock CRC mismatch: stored=0x{crc_stored:08x} calc=0x{crc_calc:08x}")
        self.total_blocks = struct.unpack_from("<Q", sb, SB_TOTAL_BLOCKS)[0]
        if self.total_blocks > len(self.data) // BLOCK_SIZE:
            raise RuntimeError("filesystem total_blocks exceeds image size")
        self.version = ver
        self.journal_start = self.total_blocks - 2 if ver >= 2 else self.total_blocks
        self.inode_table_lba = struct.unpack_from("<Q", sb, SB_INODE_TABLE_LBA)[0]
        self.inode_count = struct.unpack_from("<I", sb, SB_INODE_COUNT)[0]
        self.bitmap_lba = struct.unpack_from("<Q", sb, SB_BLOCK_BITMAP_LBA)[0]
        self.bitmap_blocks = struct.unpack_from("<I", sb, SB_BLOCK_BITMAP_BLOCKS)[0]
        self.root_inode = struct.unpack_from("<Q", sb, SB_ROOT_INODE)[0]

    def save(self):
        if self.readonly:
            return
        with open(self.path, "wb") as f:
            f.write(self.data)

    def _block_slice(self, lba):
        off = lba * BLOCK_SIZE
        return off, off + BLOCK_SIZE

    def read_block(self, lba):
        off, end = self._block_slice(lba)
        return bytes(self.data[off:end])

    def write_block(self, lba, buf):
        if len(buf) != BLOCK_SIZE:
            raise ValueError("block must be 4096 bytes")
        off, end = self._block_slice(lba)
        self.data[off:end] = buf

    def inode_offset(self, ino):
        if ino < 2 or ino >= self.inode_count:
            raise KeyError(f"invalid inode {ino}")
        return self.inode_table_lba * BLOCK_SIZE + ino * INODE_SIZE

    def read_inode(self, ino):
        off = self.inode_offset(ino)
        raw = self.data[off:off + INODE_SIZE]
        mode, uid, size = struct.unpack_from("<HHI", raw, 0)
        links, blocks, flags = struct.unpack_from("<III", raw, IN_LINKS)
        direct = list(struct.unpack_from("<12Q", raw, IN_DIRECT))
        ind1 = struct.unpack_from("<Q", raw, IN_INDIRECT1)[0]
        ind2 = struct.unpack_from("<Q", raw, IN_INDIRECT2)[0]
        ind3 = struct.unpack_from("<Q", raw, IN_INDIRECT3)[0]
        return {
            "ino": ino,
            "mode": mode,
            "uid": uid,
            "size": size,
            "links": links,
            "blocks": blocks,
            "flags": flags,
            "direct": direct,
            "indirect1": ind1,
            "indirect2": ind2,
            "indirect3": ind3,
        }

    def write_inode(self, meta):
        off = self.inode_offset(meta["ino"])
        raw = bytearray(INODE_SIZE)
        struct.pack_into("<HHI", raw, 0, meta["mode"], meta["uid"], meta["size"])
        struct.pack_into("<III", raw, IN_LINKS, meta["links"], meta["blocks"], meta["flags"])
        struct.pack_into("<12Q", raw, IN_DIRECT, *meta["direct"])
        struct.pack_into("<Q", raw, IN_INDIRECT1, meta["indirect1"])
        struct.pack_into("<Q", raw, IN_INDIRECT2, meta["indirect2"])
        struct.pack_into("<Q", raw, IN_INDIRECT3, meta["indirect3"])
        self.data[off:off + INODE_SIZE] = raw

    def alloc_inode(self):
        for ino in range(3, self.inode_count):
            meta = self.read_inode(ino)
            if meta["mode"] == 0 and meta["links"] == 0:
                return ino
        raise RuntimeError("no free inodes")

    def alloc_block(self):
        bm_off = self.bitmap_lba * BLOCK_SIZE
        bm_end = bm_off + self.bitmap_blocks * BLOCK_SIZE
        bm = self.data[bm_off:bm_end]
        for blk in range(self.bitmap_lba + self.bitmap_blocks, self.journal_start):
            bidx, bit = blk // 8, blk % 8
            if (bm[bidx] & (1 << bit)) == 0:
                self.data[bm_off + bidx] |= (1 << bit)
                self.write_block(blk, b"\x00" * BLOCK_SIZE)
                return blk
        raise RuntimeError("no free blocks (ENOSPC)")

    def free_block(self, blk):
        if blk == 0:
            return
        bm_off = self.bitmap_lba * BLOCK_SIZE
        bidx, bit = blk // 8, blk % 8
        self.data[bm_off + bidx] &= ~(1 << bit) & 0xFF

    def iter_inode_blocks(self, meta):
        for b in meta["direct"]:
            if b:
                yield b
        if meta["indirect1"]:
            ptrs = struct.unpack("<512Q", self.read_block(meta["indirect1"]))
            for b in ptrs:
                if b:
                    yield b
        if meta["indirect2"]:
            for p in struct.unpack("<512Q", self.read_block(meta["indirect2"])):
                if p:
                    for b in struct.unpack("<512Q", self.read_block(p)):
                        if b:
                            yield b
        if meta["indirect3"]:
            for p in struct.unpack("<512Q", self.read_block(meta["indirect3"])):
                if p:
                    for q in struct.unpack("<512Q", self.read_block(p)):
                        if q:
                            for b in struct.unpack("<512Q", self.read_block(q)):
                                if b:
                                    yield b

    def read_file_bytes(self, meta):
        chunks = []
        rem = meta["size"]
        for blk in self.iter_inode_blocks(meta):
            if rem <= 0:
                break
            take = min(BLOCK_SIZE, rem)
            chunks.append(self.read_block(blk)[:take])
            rem -= take
        return b"".join(chunks)

    def parse_dir_entries(self, dir_meta):
        if not (dir_meta["mode"] & IFDIR):
            raise NotADirectoryError(f"inode {dir_meta['ino']} is not a directory")
        entries = []
        for blk in self.iter_inode_blocks(dir_meta):
            buf = self.read_block(blk)
            pos = 0
            while pos + 12 <= BLOCK_SIZE:
                ino = struct.unpack_from("<Q", buf, pos)[0]
                nlen = buf[pos + 8]
                ftype = buf[pos + 9]
                if ino == 0 or nlen == 0:
                    break
                name = buf[pos + 12:pos + 12 + nlen].decode("utf-8", errors="replace")
                entries.append((name, ino, ftype))
                pos += align_up(12 + nlen, 4)
        return entries

    def write_dir_entries(self, dir_meta, entries):
        for blk in self.iter_inode_blocks(dir_meta):
            self.free_block(blk)
        dir_meta["direct"] = [0] * DIRECT_BLOCKS
        dir_meta["indirect1"] = 0
        dir_meta["indirect2"] = 0
        dir_meta["indirect3"] = 0

        blocks_data = [bytearray(BLOCK_SIZE)]
        pos = 0
        total_size = 0
        for name, ino, ftype in entries:
            raw_name = name.encode("utf-8")
            rec_len = align_up(12 + len(raw_name), 4)
            if pos + rec_len > BLOCK_SIZE:
                blocks_data.append(bytearray(BLOCK_SIZE))
                pos = 0
            cur = blocks_data[-1]
            struct.pack_into("<QBBH", cur, pos, ino, len(raw_name), ftype, 0)
            cur[pos + 12:pos + 12 + len(raw_name)] = raw_name
            pos += rec_len
            total_size = (len(blocks_data) - 1) * BLOCK_SIZE + pos

        if len(blocks_data) > DIRECT_BLOCKS:
            raise RuntimeError("directory exceeds direct blocks")
        for idx, bbuf in enumerate(blocks_data):
            blk = self.alloc_block()
            self.write_block(blk, bytes(bbuf))
            dir_meta["direct"][idx] = blk
        dir_meta["blocks"] = len(blocks_data)
        dir_meta["size"] = total_size
        self.write_inode(dir_meta)

    def resolve(self, path):
        parts = [p for p in path.split("/") if p]
        cur_ino = self.root_inode
        for p in parts:
            meta = self.read_inode(cur_ino)
            found = None
            for name, ino, _ in self.parse_dir_entries(meta):
                if name == p:
                    found = ino
                    break
            if found is None:
                raise FileNotFoundError(f"path not found: {path}")
            cur_ino = found
        return cur_ino

    def resolve_parent(self, path):
        parts = [p for p in path.split("/") if p]
        if not parts:
            raise ValueError("empty path")
        parent_path = "/" + "/".join(parts[:-1])
        return self.resolve(parent_path), parts[-1]

    def cmd_ls(self, path="/"):
        ino = self.resolve(path)
        meta = self.read_inode(ino)
        for name, child_ino, ftype in self.parse_dir_entries(meta):
            cmeta = self.read_inode(child_ino)
            kind = "d" if ftype == FT_DIR else "-"
            print(f"{kind}  ino={child_ino:<5d}  size={cmeta['size']:<8d}  {name}")

    def cmd_stat(self, path):
        ino = self.resolve(path)
        m = self.read_inode(ino)
        kind = "dir" if (m["mode"] & IFDIR) else "file"
        print(f"path: {path}\ninode: {ino}\ntype: {kind}\nmode: 0x{m['mode']:04x}\n"
              f"size: {m['size']}\nlinks: {m['links']}\nblocks: {m['blocks']}")

    def cmd_cat(self, path, out_path=None):
        ino = self.resolve(path)
        m = self.read_inode(ino)
        if m["mode"] & IFDIR:
            raise IsADirectoryError(path)
        data = self.read_file_bytes(m)
        if out_path:
            with open(out_path, "wb") as f:
                f.write(data)
        else:
            sys.stdout.buffer.write(data)

    def cmd_mkdir(self, path):
        parent_ino, name = self.resolve_parent(path)
        pmeta = self.read_inode(parent_ino)
        entries = self.parse_dir_entries(pmeta)
        if any(n == name for n, _, _ in entries):
            raise FileExistsError(path)
        new_ino = self.alloc_inode()
        dmeta = {
            "ino": new_ino, "mode": IFDIR | 0o755, "uid": 0,
            "size": 0, "links": 2, "blocks": 0, "flags": IFLAG_DIR,
            "direct": [0] * DIRECT_BLOCKS, "indirect1": 0,
            "indirect2": 0, "indirect3": 0,
        }
        self.write_inode(dmeta)
        self.write_dir_entries(dmeta, [(".", new_ino, FT_DIR), ("..", parent_ino, FT_DIR)])
        entries.append((name, new_ino, FT_DIR))
        self.write_dir_entries(pmeta, entries)
        self.save()

    def cmd_write(self, host_src, fs_dst):
        with open(host_src, "rb") as f:
            payload = f.read()
        parent_ino, name = self.resolve_parent(fs_dst)
        pmeta = self.read_inode(parent_ino)
        entries = self.parse_dir_entries(pmeta)

        existing = [(n, i, t) for n, i, t in entries if n == name]
        if existing:
            file_ino = existing[0][1]
            old = self.read_inode(file_ino)
            if old["mode"] & IFDIR:
                raise IsADirectoryError(fs_dst)
            for b in self.iter_inode_blocks(old):
                self.free_block(b)
            if old["indirect1"]:
                self.free_block(old["indirect1"])
            if old["indirect2"]:
                self.free_block(old["indirect2"])
            if old["indirect3"]:
                self.free_block(old["indirect3"])
        else:
            file_ino = self.alloc_inode()
            entries.append((name, file_ino, FT_REG))
            self.write_dir_entries(pmeta, entries)

        nblocks = (len(payload) + BLOCK_SIZE - 1) // BLOCK_SIZE

        direct = [0] * DIRECT_BLOCKS
        ind1 = 0
        ind1_ptrs = [0] * INDIRECT_PER_BLOCK
        ind2 = 0
        ind2_ptrs = [0] * INDIRECT_PER_BLOCK
        ind2_sub_ptrs = {}   # ind2 slot -> [512 data ptrs]
        ind2_sub_blk = {}    # ind2 slot -> ind1 block LBA
        ind3 = 0
        ind3_ptrs = [0] * INDIRECT_PER_BLOCK
        ind3_mid_ptrs = {}   # ind3 slot -> [512 ind1 ptrs]
        ind3_mid_blk = {}    # ind3 slot -> ind2 block LBA
        ind3_sub_ptrs = {}   # (ind3 slot, ind2 slot in mid) -> [512 data ptrs]
        ind3_sub_blk = {}    # (ind3 slot, ind2 slot) -> ind1 block LBA
        alloc_cnt = 0

        def alloc_data(i):
            nonlocal alloc_cnt
            chunk = payload[i * BLOCK_SIZE:(i + 1) * BLOCK_SIZE]
            padded = chunk + b"\x00" * (BLOCK_SIZE - len(chunk))
            blk = self.alloc_block()
            self.write_block(blk, padded)
            alloc_cnt += 1
            return blk

        for i in range(nblocks):
            if i < DIRECT_BLOCKS:
                direct[i] = alloc_data(i)
            elif i < DIRECT_BLOCKS + INDIRECT_PER_BLOCK:
                if ind1 == 0:
                    ind1 = self.alloc_block()
                    alloc_cnt += 1
                ind1_ptrs[i - DIRECT_BLOCKS] = alloc_data(i)
            elif i < DIRECT_BLOCKS + INDIRECT_PER_BLOCK + INDIRECT2_PER_BLOCK:
                if ind2 == 0:
                    ind2 = self.alloc_block()
                    alloc_cnt += 1
                rel = i - DIRECT_BLOCKS - INDIRECT_PER_BLOCK
                slot, off = divmod(rel, INDIRECT_PER_BLOCK)
                if slot not in ind2_sub_ptrs:
                    ind2_sub_ptrs[slot] = [0] * INDIRECT_PER_BLOCK
                    ind2_sub_blk[slot] = self.alloc_block()
                    alloc_cnt += 1
                    ind2_ptrs[slot] = ind2_sub_blk[slot]
                ind2_sub_ptrs[slot][off] = alloc_data(i)
            else:
                if ind3 == 0:
                    ind3 = self.alloc_block()
                    alloc_cnt += 1
                rel = i - DIRECT_BLOCKS - INDIRECT_PER_BLOCK - INDIRECT2_PER_BLOCK
                s3, rem = divmod(rel, INDIRECT2_PER_BLOCK)
                s2, off = divmod(rem, INDIRECT_PER_BLOCK)
                if s3 not in ind3_mid_blk:
                    ind3_mid_blk[s3] = self.alloc_block()
                    alloc_cnt += 1
                    ind3_ptrs[s3] = ind3_mid_blk[s3]
                    ind3_mid_ptrs[s3] = [0] * INDIRECT_PER_BLOCK
                key = (s3, s2)
                if key not in ind3_sub_ptrs:
                    ind3_sub_ptrs[key] = [0] * INDIRECT_PER_BLOCK
                    ind3_sub_blk[key] = self.alloc_block()
                    alloc_cnt += 1
                    ind3_mid_ptrs[s3][s2] = ind3_sub_blk[key]
                ind3_sub_ptrs[key][off] = alloc_data(i)

        if ind1:
            self.write_block(ind1, struct.pack("<512Q", *ind1_ptrs))
        for slot, ptrs in ind2_sub_ptrs.items():
            self.write_block(ind2_sub_blk[slot], struct.pack("<512Q", *ptrs))
        if ind2:
            self.write_block(ind2, struct.pack("<512Q", *ind2_ptrs))
        for key, ptrs in ind3_sub_ptrs.items():
            self.write_block(ind3_sub_blk[key], struct.pack("<512Q", *ptrs))
        for slot, ptrs in ind3_mid_ptrs.items():
            self.write_block(ind3_mid_blk[slot], struct.pack("<512Q", *ptrs))
        if ind3:
            self.write_block(ind3, struct.pack("<512Q", *ind3_ptrs))

        fmeta = {
            "ino": file_ino, "mode": IFREG | 0o644, "uid": 0,
            "size": len(payload), "links": 1, "blocks": alloc_cnt,
            "flags": IFLAG_REG, "direct": direct, "indirect1": ind1,
            "indirect2": ind2, "indirect3": ind3,
        }
        self.write_inode(fmeta)
        self.save()

    def cmd_rm(self, path):
        if path.strip("/") in ("", ".", ".."):
            raise PermissionError("cannot remove root")
        parent_ino, name = self.resolve_parent(path)
        pmeta = self.read_inode(parent_ino)
        entries = self.parse_dir_entries(pmeta)
        match = [e for e in entries if e[0] == name]
        if not match:
            raise FileNotFoundError(path)
        _, target_ino, ftype = match[0]
        tmeta = self.read_inode(target_ino)
        if ftype == FT_DIR:
            sub = [n for n, _, _ in self.parse_dir_entries(tmeta) if n not in (".", "..")]
            if sub:
                raise OSError(f"directory not empty: {path}")
        for blk in self.iter_inode_blocks(tmeta):
            self.free_block(blk)
        if tmeta["indirect1"]:
            self.free_block(tmeta["indirect1"])
        if tmeta["indirect2"]:
            self.free_block(tmeta["indirect2"])
        if tmeta["indirect3"]:
            self.free_block(tmeta["indirect3"])
        self.write_inode({
            "ino": target_ino, "mode": 0, "uid": 0, "size": 0, "links": 0,
            "blocks": 0, "flags": 0, "direct": [0] * DIRECT_BLOCKS, "indirect1": 0,
            "indirect2": 0, "indirect3": 0,
        })
        self.write_dir_entries(pmeta, [e for e in entries if e[0] != name])
        self.save()


def do_mkfs(img, blocks, size, inodes):
    if blocks is None and size is None:
        raise SystemExit("mkfs requires --blocks or --size")
    total_blocks = parse_size(size) // BLOCK_SIZE if size else blocks
    journal_blocks = 2
    if total_blocks < 100 + journal_blocks:
        raise SystemExit("filesystem too small (minimum ~102 blocks including journal)")
    inode_table_blocks = align_up(inodes, INODES_PER_BLOCK) // INODES_PER_BLOCK
    bm_blocks = align_up(total_blocks, 32768) // 32768
    for _ in range(5):
        data_blocks = total_blocks - 1 - inode_table_blocks - bm_blocks
        bm_blocks = align_up(data_blocks + bm_blocks, 32768) // 32768
    bm_lba = 1 + inode_table_blocks
    first_data = bm_lba + bm_blocks
    journal_start = total_blocks - journal_blocks
    if first_data >= journal_start:
        raise SystemExit("no space for data blocks")

    image = bytearray(total_blocks * BLOCK_SIZE)
    sb = bytearray(BLOCK_SIZE)
    struct.pack_into("<IIII", sb, 0, MAGIC, VERSION, BLOCK_SIZE, 0)
    struct.pack_into("<QQII", sb, SB_TOTAL_BLOCKS, total_blocks, 1, inodes, INODE_SIZE)
    struct.pack_into("<QIQ", sb, SB_BLOCK_BITMAP_LBA, bm_lba, bm_blocks, 2)
    struct.pack_into("<I", sb, SB_CRC32, zlib.crc32(sb[:SB_CRC32]) & 0xFFFFFFFF)
    image[0:BLOCK_SIZE] = sb

    # Mark superblock, inode table, bitmap, and root block used
    used = {0, first_data, journal_start, journal_start + 1}
    used.update(range(1, 1 + inode_table_blocks))
    used.update(range(bm_lba, bm_lba + bm_blocks))
    bm_off = bm_lba * BLOCK_SIZE
    for blk in used:
        image[bm_off + blk // 8] |= (1 << (blk % 8))

    # Root dir block + inode 2
    rdir = bytearray(BLOCK_SIZE)
    struct.pack_into("<QBBH", rdir, 0, 2, 1, FT_DIR, 0)
    rdir[12] = ord(".")
    e2 = align_up(13, 4)
    struct.pack_into("<QBBH", rdir, e2, 2, 2, FT_DIR, 0)
    rdir[e2 + 12:e2 + 14] = b".."
    rsize = align_up(e2 + 14, 4)
    image[first_data * BLOCK_SIZE:(first_data + 1) * BLOCK_SIZE] = rdir

    ino2 = bytearray(INODE_SIZE)
    struct.pack_into("<HHI", ino2, 0, IFDIR | 0o755, 0, rsize)
    struct.pack_into("<III", ino2, IN_LINKS, 2, 1, IFLAG_DIR)
    struct.pack_into("<Q", ino2, IN_DIRECT, first_data)
    i2_off = BLOCK_SIZE + 2 * INODE_SIZE
    image[i2_off:i2_off + INODE_SIZE] = ino2

    with open(img, "wb") as f:
        f.write(image)
    print(f"mkfs: {img} blocks={total_blocks} inodes={inodes} root_lba={first_data}")


def main():
    ap = argparse.ArgumentParser(description="AINA-FS host CLI toolset")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_mk = sub.add_parser("mkfs")
    p_mk.add_argument("img")
    p_mk.add_argument("--blocks", type=lambda s: int(s, 0))
    p_mk.add_argument("--size")
    p_mk.add_argument("--inodes", type=int, default=512)

    p_ls = sub.add_parser("ls")
    p_ls.add_argument("img")
    p_ls.add_argument("path", nargs="?", default="/")

    p_st = sub.add_parser("stat")
    p_st.add_argument("img")
    p_st.add_argument("path")

    p_md = sub.add_parser("mkdir")
    p_md.add_argument("img")
    p_md.add_argument("path")

    p_wr = sub.add_parser("write")
    p_wr.add_argument("img")
    p_wr.add_argument("src")
    p_wr.add_argument("dst")

    p_ct = sub.add_parser("cat")
    p_ct.add_argument("img")
    p_ct.add_argument("src")
    p_ct.add_argument("dst", nargs="?")

    p_rm = sub.add_parser("rm")
    p_rm.add_argument("img")
    p_rm.add_argument("path")

    args = ap.parse_args()
    if args.cmd == "mkfs":
        do_mkfs(args.img, args.blocks, args.size, args.inodes)
        return
    ro = args.cmd in ("ls", "stat", "cat")
    fs = AinaFSImage(args.img, readonly=ro)
    if args.cmd == "ls":
        fs.cmd_ls(args.path)
    elif args.cmd == "stat":
        fs.cmd_stat(args.path)
    elif args.cmd == "mkdir":
        fs.cmd_mkdir(args.path)
    elif args.cmd == "write":
        fs.cmd_write(args.src, args.dst)
    elif args.cmd == "cat":
        fs.cmd_cat(args.src, args.dst)
    elif args.cmd == "rm":
        fs.cmd_rm(args.path)


if __name__ == "__main__":
    main()
