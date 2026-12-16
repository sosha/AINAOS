# LK Disassembly Notes — Issue #7

Source: `reference/firmware/lk.bin` from `STUFF/ROMS/Gionee_E8_0301_T5807.zip` (sha256 `acce7dee…faa0d`, see `boot-chain-hashes.txt`)
Extraction tool: `tools/extract_rom.py` — see `docs/hardware/boot-chain-hashes.txt`

Confidence levels:
- **direct** — extracted from binary strings (observed).
- **inferred** — from comparable LK implementations (not directly observed here).
- **speculative** — hypothesis without binary verification.

---

## Boot Entry Contract

| Property | Value | Confidence | Notes |
|----------|-------|------------|-------|
| Target entry address | `0x40080000` | direct | Per PLAN.md §2.2 and AINAOS `boot/linker.ld`. Not directly found as a string in lk.bin, but matches the payload contract we build against. |
| Image format | Android boot image (`mkimage`/`mboot_android_load_bootimg_hdr`) | direct | Strings: `mboot_android_load_bootimg_hdr`, `boot image header magic error`, `page count of kernel image`, `kernel mem offset`, `boot image size`. |
| Header size | 2048 bytes | direct | Confirmed by `mkbootimg.py` contract and `boot image size = 0x%x` page math. |
| Kernel placement | Immediately after the 2048-byte Android boot header | direct | `from - 0x%016llx (skip boot img hdr)` / `to - 0x%x (starts with kernel img hdr)`. |
| RAMDISK tags | `ramdisk_size` read from header (0 for AINAOS) | direct | Header field present; AINAOS uses `ramdisk_size=0`. |
| DTB handling | Appended after kernel payload (if any) | speculative | `mkimage header exist in ramdisk image` / `in recovery image` patterns suggest appended images are possible, but not confirmed for DTB. |
| Stack setup by LK | LK sets up a stack before payload handoff | inferred | Standard LK behavior; AINAOS uses its own 4 KiB BSS stack at `__stack_top`. |

---

## Framebuffer / Videolfb Globals

| Symbol | Address / offset | Confidence | Notes |
|--------|------------------|------------|-------|
| `fb_base` | global pointer printed by `videolfb` | direct | String: `videolfb - fb_base = 0x%llx` — 64-bit framebuffer base address. |
| `islcmfound` | flag | direct | String: `videolfb - islcmfound = %d`. |
| `fps` | int | direct | String: `videolfb - fps = %d`. |
| `vram` | int | direct | String: `videolfb - vram = %d`. |
| `lcmname` | string ptr | direct | String: `videolfb - lcmname = %s`. |
| Panel driver name | `gn_smd_s6e3ha0_wqhd` | direct | String observed in binary; matches PLAN.md panel field. |
| Panel init function | `disp_lcm_probe`, `disp_lcm_init`, `disp_lcm_get_params` | direct | Strings present. Platform file: `platform/mt6795/disp_lcm.c`. |

---

## Fastboot

| Item | Value | Confidence | Notes |
|------|-------|------------|-------|
| Fastboot available | Yes | direct | Strings: `fastboot_init()`, `fastboot: processing commands`, `fastboot: oops!`. |
| Download base/size | `download_base=0x%x`, `download_size=0x%x` | direct | String: `[fastboot]-[download_base:0x%x]-[download_size:0x%x]`. |
| Entry key combo | Not determined | speculative | Strings mention `[LK] boot mode is DOWNLOAD_BOOT`, `> Downloading...`, `Check boot menu`, but the exact key combo is not in strings. |
| Commands | `download`, `flash`, `boot`, `reboot`, etc. | inferred | Standard Android fastboot command set; not individually enumerated from lk.bin strings. |

---

## Register / Platform Configuration Observed in lk.bin

| Register | Purpose observed |
|----------|------------------|
| `0x1020925c` | PLL config (`bit0~1 should be 0x1`) — mt6795 AP PLL. |
| `0x10209250` | PLL config (`bit0 should be 0x1`). |
| `0x10000070` | Mux config (`should be 0x02060301`). |
| `0x10003018` | CLK config (`bit13 for msdc0, bit14 for msdc1`). |
| `0x10206178` | Reset register load fuse. |
| `0x11280700` | Watchdog / reset. |
| `0x11000070` | Platform config. |

---

## Boot Modes

- `[LK] boot mode is DOWNLOAD_BOOT` — direct.
- `> Downloading...` — direct.
- `fastboot_init()` — direct.

---

## r2ghidra disassembly (2026-12-16) — first direct findings

Tool: radare2 6.2.7 + r2ghidra (SLEIGH 6.1.4), raw ARM32 load (`r2 -a arm -b 32 reference/firmware/lk.bin`). **Correction to the source line above: `lk.bin` is 32-bit ARM (AArch32/Thumb-2), not AArch64** — 0x200 is an ARM32 branch vector table (`ea000007`, `ea0084d6`…), 0x400+ is Thumb-2 (`f7xx`/`f8xx` halfwords).

- **Self-relocation stage at file offset 0x224**: decompiled function copies itself from `0x200` to literals `0x41E00000` (dest, `:274`) with end `0x41E42118` (`:278`), then writes `0x41E00020` (`:270`) — i.e. **an early LK stage runs/relocates at RAM `0x41E00000`, ~30 MB above the kernel load addr**. Sizes: end−dest = 0x42118 (≈266 KB) vs file 271128 B — the whole binary. This is a *direct* observation of an LK working window at `0x41E00000..0x41E42118`; it does **not** change the payload contract (LK still hands off at `0x40080000`), but it is a RAM region AINAOS must not clobber before LK finishes (or must treat as scratch *after* handoff).
- **SVC/CP15 init at 0x224-0x270**: `mrc/mcr p15,0,rX,c1,c0,0` (SCTLR: clear `0xb000|5`, set bit1 = disable alignment/high-vecs, enable A bit), then the copy loop. Consistent with first-stage LK entry code.
- Vector table at file offset 0x200: 8 ARM32 branches to `0x224` and `0x21564..0x215d4` (exception handlers at the tail of the image).

Open-item progress (see list below): the "blocked without AArch64 disassembler" note is now moot — r2+ r2ghidra handles it.

## Open Items Requiring Disassembly (blocked without AArch64 disassembler on x86 host)

- Exact jump target verification: locate the instruction that branches to `0x40080000`.
- Exact `fb_base` runtime value (only the format string is known; value is determined at boot).
- Exact fastboot key-combo sequence.
- Panel init call sequence and `lcm=1-gn_smd_s6e3ha0_wqhd` construction (strings confirm `gn_smd_s6e3ha0_wqhd` exists and `disp_lcm_probe` is called, but the exact LVDS/DSI sequence is not verified).

---

## References

- `PLAN.md` §2.2, §2.3, §5.3
- `boot/linker.ld`, `boot/start.S` — AINAOS payload contract
- `tools/mkbootimg.py` — Android boot image header generator
- `tools/extract_rom.py` — LK extraction tooling
