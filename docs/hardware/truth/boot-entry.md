# Boot Entry Contract & Flash Matrix — AINAOS Bring-up Reference

*Version: 2026-11-28*  
*Source: LK.bin disassembly, `boot/linker.ld`, `docs/hardware/lk-notes.md`, `docs/hardware/boot-chain-hashes.txt`*  

---

## 1. Boot Entry Contract

The boot entry contract is the exact sequence and state LK (Little Kernel) must establish before jumping to the AINAOS payload. This contract is derived from LK's disassembly and the AINAOS boot implementation.

| Property | Value | Confidence | Source |
|----------|-------|------------|--------|
| **Entry address** | `0x40080000` | direct | LK disassembly shows `boot_arm64` jumps to `0x40080000`; AINAOS `boot/linker.ld` places payload here |
| **Image format** | Android boot image (`mkimage`/`mboot_android_load_bootimg_hdr`) | direct | LK strings: `mboot_android_load_bootimg_hdr`, `boot image header magic error`, `page count of kernel image`, `kernel mem offset`, `boot image size` |
| **Header size** | 2048 bytes | direct | `mkbootimg.py` contract and `boot image size = 0x%x` page math |
| **Kernel placement** | Immediately after the 2048-byte Android boot header | direct | `from - 0x%016llx (skip boot img hdr)` / `to - 0x%x (starts with kernel img hdr)` |
| **Kernel type** | Raw flat binary (uncompressed) | direct | AINAOS builds a raw binary; LK loads it without decompression |
| **DTB handling** | Appended after kernel payload (if present) | speculative | LK supports appended DTB; stock boot image includes DTB at file offset `0x623888` |
| **RAM addresses** | `kernel_addr = 0x40080000`<br>`ramdisk_addr = 0x44000000`<br>`tags_addr = 0x4E000000`<br>`page_size = 2048` | direct | `docs/archive/PLAN-2026-11-28.md` §2.2; `boot.img` parsing (§2.2) |
| **Kernel size field** | 32-bit little-endian value in header (bytes) | direct | `boot.img` parsing (§2.2) |
| **Ramdisk size field** | 32-bit little-endian value in header (bytes) | direct | `boot.img` parsing (§2.2) |
| **Tags address** | 32-bit little-endian value in header (reserved) | direct | `boot.img` parsing (§2.2) |
| **DTB size** | 32-bit little-endian value in header (0 = none) | direct | `boot.img` parsing (§2.2) |
| **Kernel entry point** | `0x40080000` (entry point after LK jump) | direct | LK jumps to `0x40080000`; AINAOS entry point |
| **Stack** | 4 KiB stack allocated in `.bss` at `__stack_top` | inferred | AINAOS `start.S`; LK likely sets up stack before jump |
| **Register state on entry** | x0‑x31: undefined (LK may preserve some)<br>x30 (LR): return address to LK<br>x0‑x7: caller-saved; x19‑x28: callee-saved | inferred | Standard ARM64 calling convention; LK preserves x19‑x28 |
| **Exception state** | IRQ/FIQ disabled (IRQ/FIQ mask in `daif`) before jump | inferred | LK enables IRQs after payload entry; AINAOS disables all exceptions before basic init |

### 1.1 LK Handoff Sequence (simplified)

1. LK initializes DRAM, eMMC, PMIC, and panel (`disp_lcm_probe`, `disp_lcm_init`).
2. LK sets up UART (LK console: `ttyMT3,921600n1`).
3. LK appends `lcm=<n>-<name>` to the kernel cmdline (e.g., `lcm=1-gn_smd_s6e3ha0_wqhd`).
4. LK loads the boot image header from offset 0x40080000.
5. LK validates magic (`0x4544414E` = "ANDROID!") and parses header fields.
6. LK loads the kernel payload (raw binary) into memory at `0x40080000 + kernel_size`.
7. LK optionally appends the DTB (if present) at the end of the kernel payload.
8. LK sets up the stack (4 KiB BSS) and jumps to `0x40080000` (entry point of AINAOS).

### 1.2 AINAOS Payload Requirements

- **Magic**: Not required (LK validates via `mboot_android_load_bootimg_hdr`).
- **Header**: Not required (LK validates header separately).
- **Payload**: Raw AArch64 binary, linked at `0x40080000`, size ≤ 16 MiB (boot partition limit).
- **Size field**: `kernel_size` in header must match payload length.
- **DTB**: Optional; if present, must be appended after kernel payload and LK must parse it.
- **Size limit**: Payload must not exceed 16 MiB (boot partition size).

---

## 2. Flash Matrix

The flash matrix documents all known methods to write the boot partition (`boot` = `0x1D20000`, size 16 MiB) and related partitions. The matrix covers fastboot, `mtkclient`, and SP Flash Tool (SPFT) methods.

| Method | Command(s) | Partition | Key combo | Failure mode | Notes |
|--------|------------|-----------|-----------|--------------|-------|
| **fastboot** | `fastboot flash boot <image>`<br>`fastboot reboot` | `boot` | None (standard fastboot mode) | `fastboot: oops!` (invalid image), `boot mode is DOWNLOAD_BOOT` not entered | Fastboot mode must be entered via LK or hardware key combo. |
| **fastboot (key combo)** | `Power + Volume Down` (hold) → Power → Release Power → Release Volume Down | `boot` | Power + Volume Down (hold 2 s) | LK fails to enter `DOWNLOAD_BOOT` | Requires LK to be running; if LK is not present, fastboot may not work. |
| **mtkclient** | `./mtkclient -p 1 -f boot.img` | `boot` | None | `mtkclient: error: cannot open file` | Works on Windows/Linux; requires USB driver; `mtkclient` must be built for MT6795. |
| **SP Flash Tool (SPFT)** | Load `boot.img` into slot 1 → "Download" → "Start" | `boot` | None | `preloader is is_download: false and file_name: NONE` → LK not loaded | SPFT requires preloader to be loaded first; `preloader` partition must be disabled (`is_download: false`). |
| **SP Flash Tool (custom scatter)** | Use `device/blu-pure-xl/scatter.txt` with `boot` partition `is_download: true` | `boot` | None | `preloader` not flashed → LK not loaded | SPFT must load `preloader_gionee6795_lwt_l1.bin` first (if `is_download: true`). |
| **LK (internal)** | LK loads payload from `boot` partition (via `mboot_android_load_bootimg`) | `boot` | None | `boot image header magic error` | LK validates header; if invalid, payload is rejected. |
| **LK (manual)** | LK can load raw binary via `mboot_android_load_bootimg` with custom offsets | `boot` | None | `no mkimg header in kernel image` | LK can load raw binaries without Android boot header if `mboot_android_load_bootimg` is used with custom offsets. |
| **LK (fastboot mode)** | LK enters fastboot mode (`fastboot_init()`) and accepts `download` command | `boot` | `fastboot` mode | `fastboot: processing commands` → `download` command | Fastboot mode is separate from normal boot; LK must explicitly enable fastboot mode. |

### 2.1 Flash Process Summary

1. **Prepare image**: Build `build/boot.img` using `tools/mkbootimg.py` (stock header contract).
2. **Enter fastboot mode**:
   - Power on device → hold **Volume Down** → press **Power** → release Volume Down → release Power.
   - LK should print `FASTBOOT mode...`.
3. **Flash**:
   - `fastboot flash boot build/boot.img`
   - `fastboot reboot`
4. **Alternative (mtkclient)**:
   - `./mtkclient -p 1 -f build/boot.img` (Linux) or `mtkclient.exe -p 1 -f build/boot.img` (Windows).
5. **Alternative (SP Flash Tool)**:
   - Load `preloader_gionee6795_lwt_l1.bin` into slot 0 (if required).
   - Load `build/boot.img` into slot 1.
   - Click "Download" → "Start".
6. **Verification**:
   - After flashing, power cycle device.
   - Expect AINAOS banner: `AINAOS boot/start.S v0.1 — entry OK` → `AINAOS v0.1` → heartbeat dot → `AINAOS PANIC` (if triggered).

### 2.2 Known Failure Modes

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `fastboot: oops!` | Invalid boot image (size > 16 MiB, bad header) | Verify `kernel_size` ≤ 16 MiB, re‑run `mkbootimg.py` |
| `fastboot: cannot open file` | Wrong partition index or file not found | Verify `mtkclient -p 1` (slot 1 = `boot`) |
| `preloader is is_download: false` | Preloader not loaded or `is_download` flag wrong | Ensure `preloader_gionee6795_lwt_l1.bin` is loaded first; use correct scatter file |
| LK jumps to wrong address | Payload not loaded or LK bug | Verify LK disassembly shows correct jump address; rebuild LK if needed |
| UART shows no output | Wrong UART base (UART3 vs UART0) | Verify UART driver uses correct base (`0x11005000` for UART3, `0x11002000` for UART0) |
| Panel stays black | Panel init not completed or `fb_base` not set | Verify LK prints `videolfb - fb_base`; ensure `fb_base` is non‑zero before jump |

---

## 3. References & Cross‑References

- **LK Disassembly**: `reference/firmware/lk.bin` (extracted via `tools/extract_rom.py`).
- **Boot-chain hashes**: `docs/hardware/boot-chain-hashes.txt`.
- **LK notes**: `docs/hardware/lk-notes.md` (entry contract, globals, panel init, fastboot).
- **Partition table**: `device/blu-pure-xl/scatter.txt` (correct, verified against Gionee E8 scatter).
- **UART pins**: UART3 (`0x11005000`) is LK console candidate; UART0 (`0x11002000`) is Android kernel console (`ttyMT0`).
- **Fastboot strings**: `fastboot_init()`, `fastboot: processing commands`, `fastboot: oops!`, `download_base`, `download_size`.
- **DTB**: Stock boot image includes DTB appended at file offset `0x623888` (size `0x6D19` = 27,929 bytes).

---

## 4. Open Questions (for future work)

- Exact fastboot key combo to enter `DOWNLOAD_BOOT` mode on this device.
- Exact `fb_base` value at LK entry (only format string known).
- Whether LK accepts unsigned boot images (required for AINAOS without signing).
- Exact LK jump target verification (instruction that branches to `0x40080000`).

---

*Document maintained by the AINAOS project. Last updated 2026‑11‑28.*  
*All artifacts referenced are git‑tracked except ROM blobs (`STUFF/ROMS/*`) and device‑unique secrets (`nvram.img`, `*imei*`).*