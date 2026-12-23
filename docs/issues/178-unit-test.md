# #178 (Phase 6) — Unit test: mmap a 50 MB file, sequential access, verify page‑ins

## Context
Issue #178 requires a unit test that:
1. Generates a 50 MB weight blob (via `tools/gen_tiny_llm.py --scale large`).
2. `mmap`s the file (using the new `SYS_MMAP = 37`).
3. Accesses the mapped pages sequentially.
4. Verifies that demand‑paging page‑ins occur (e.g., by observing debug output or a per‑VA "resident" counter).

## Tasks
1. Extend or create `tests/unit/test_mmap_demand_paging.sh`.
2. Build the kernel with the required feature macros (e.g., `PLATFORM_MT6795=1`, `AFS_SELFTEST=1`).
3. Generate the 50 MB blob on the host with `python3 tools/gen_tiny_llm.py --scale large --output /tmp/llm_weights_50mb.bin`.
4. Write the blob into the AINA‑FS via the shell (`dd`/`cp`) or have the test mount the FS image.
5. Use a small user program (or shell) to call `mmap` with `MAP_PRIVATE|MAP_ANONYMOUS`? Actually map the file:
   - `SYS_MMAP` with `va = USER_MMAP_BASE + offset`, `fd = file`, `len = page_size * n_pages`.
   - Access each page in order (e.g., `memcpy` pattern or read/write loop).
6. Check kernel debug output for each page‑in (e.g., `PAGEIN va=...` messages) or expose a "resident" bitmap print at test end.

## Acceptance
- Test passes only if the 50 MB file is mmap'd and sequential access causes exactly one page‑in per 4 KB page (or at least the pages accessed appear resident).
- QEMU boots with the kernel and the test script runs to completion.

## Files
- `tests/unit/test_mmap_demand_paging.sh`
- `tools/gen_tiny_llm.py` (already exists)
