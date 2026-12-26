# #178 (Phase 2b) — Create swap file `/swap/pagefile.swp` via AINA‑FS

## Context
Demand paging needs a backing store. AINA‑FS already provides `afs_create_file`, `afs_write_file`, `afs_read_file`. We need a dedicated swap file at `/swap/pagefile.swp` (e.g. 32 MB) created at boot so that `page_out` can write evicted pages and `page_in` can read them back.

## Tasks
1. Ensure `/swap` directory exists on the AINA‑FS root at boot.
2. Create `/swap/pagefile.swp` via `afs_create_file` / `afs_write_file`.
3. Expose helper functions `swap_read(offset, buf, len)` and `swap_write(offset, buf, len)` that call `afs_read_file` / `afs_write_file` on `/swap/pagefile.swp`.
4. Record the swap file inode and size globally for use by `page_in`/`page_out`.
5. On each boot, zero‑initialize the swap file header/metadata region.

## Files
- `fs/ainafs/ainafs.S` — add swap file creation and read/write helpers.
- Call sites in `kernel/mm/buddy.S` and `kernel/el0.S`.

## Acceptance
- Kernel boots and `afs_read_file("/swap/pagefile.swp", ...)` returns valid data.
- Swap file size at least 32 MB; pages written by `swap_write` are readable back by `swap_read`.
