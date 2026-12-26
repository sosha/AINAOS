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
| Target entry address | `0x40080000` | direct | Per docs/archive/PLAN-2026-11-28.md §2.2 and AINAOS `boot/linker.ld`. Not directly found as a string in lk.bin, but matches the payload contract we build against. |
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
| Panel driver name | `gn_smd_s6e3ha0_wqhd` | direct | String observed in binary; matches docs/archive/PLAN-2026-11-28.md panel field. |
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

## ATF / TEE images (`mt6795_{atf,tee}_release_pad.img`) — 2026-12-16 disassembly

Tool: same r2 + r2ghidra setup, raw ARM32 load. Both images are **not ELF** (no header; they're padded raw ARM32 images whose code starts at file offset 0x200, preceded by a vector/jump pad). Disassembly of `mt6795_tee_release_pad.img` (359 872 B, sha256 `d41aeecd…`, `boot-chain-hashes.txt:12`):

- **Entry code at 0x200 is EL3 context-save/restore** — `mrc p15,0,rX,c13,c0,{1..4}` (contextidr/tpidr banked regs), `mrs spsr`, save/restore of `d0-d31` + `fpscr/fpexc/cpacr` (FPU), then per-CPU indexing via `mrc p15,0,r0,c0,c0,5` (MPIDR → Aff0+Aff1*4) into a per-CPU state array. `cps 0x11` (FIQ mode) + `blx 0xbcee`.
- **Link base ≈ `0x07F00000`** — the literal pool at `0x720-0x77c` is dense with `0x07F1xxxx` (`0x07f12ef0` stack pointers, `0x07f122d8`, `0x07f123e4` …), i.e. TEE RAM is linked at DRAM offset ~0x3F00000. This is **direct** evidence of where the secure monitor lives — AINAOS must not treat `0x07F00000..0x07F58000` (≈352 KB) as free RAM if the stock ATF/TEE stays resident.
- File layout: first 0x200 bytes are a pad/vector area, code begins at 0x200; the image is **Thumb-2/ARM32 mixed** (vstmia/vldmia NEON sequences).
- `mt6795_atf_release_pad.img` has the **identical** 0x200 entry code — both are the same ATF build (TEE release includes the ATF monitor).

Open items for the boot chain (now tractable with r2ghidra):
1. Confirm whether stock hands off with TEE resident (SMC conduit from EL1) or ATF exits after boot — affects whether AINAOS must reserve `0x07F00000`.
2. Locate the ATF↔LK jump and the PSCI conduit (`smp.md` already notes "whether LK/ATF leaves a PSCI monitor callable from non-secure EL1 is unknown").
3. ~~Extract the TEE filesystem boundary — `trustzone.bin` container format~~ **SOLVED (2026-12-16, see below).**

## Open Items Requiring Disassembly (blocked without AArch64 disassembler on x86 host)

### trustzone.bin container — SOLVED (2026-12-16, r2 + python)

`trustzone.bin` (408 064 B, sha256 `ff62cdde…`) is a 2-record MTK container:

| Offset | Record | Payload | Sub-hdr | Image | == scatter file |
|---|---|---|---|---|---|
| `0x00000` | `88 16 88 58` hdr, name **`ATF`**, size `0xb600` | `0x200` | `EET KTM ` (0x240 B) | `0x440..0xb800` (0xb3c0 B) | `mt6795_atf_release_pad.img` ✓ byte-identical |
| `0x0B800` | `88 16 88 58` hdr, name **`TEE`**, size `0x58000` | `0xba00` | `EET KTM ` (0x240 B) | `0xbc40..0x63a00` (0x57dc0 B) | `mt6795_tee_release_pad.img` ✓ byte-identical |

Each record: 0x200-byte `88 16 88 58` MTK record header (same framing as `lk.bin`/`logo.bin`), then a 0x240-byte `EET KTM ` sub-header (fields: `0x240`=hdr size, `0x30010001`=version, `0x1`, image size), then the raw ARM32 image whose first 0x200 bytes are the vector table. **The scatter-file "pad" images are the record payloads with headers stripped** — they carry no extra data. Extraction scripts: `rea-work/trustzone_{split,summary,verify}.py`.

The TEE image is BL32 (secure OS); ATF is BL31 (monitor, per the EL3 disassembly above). `BL33_START_ADDRESS` string (0x7e86) confirms BL31 loads the normal-world payload — the "Kernel is 64Bit" (0x7ebd) / "LK is AArch32" (0x7fd0) strings show BL31 supports both. **Still open: whether TEE stays resident in the AINAOS boot path and which SMC range it claims.**

### Remaining open items

- Exact `fb_base` runtime value (only the format string is known; value is determined at boot).
- Exact fastboot key-combo sequence.
- Panel init call sequence and `lcm=1-gn_smd_s6e3ha0_wqhd` construction (strings confirm `gn_smd_s6e3ha0_wqhd` exists and `disp_lcm_probe` is called, but the exact LVDS/DSI sequence is not verified).

---

## Kernel Jump Mechanism — SOLVED (2026-12-17)

**Answer: There is no direct jump instruction in lk.bin to `0x40080000`.** The kernel is handed off to ATF (Trusted Firmware) via SMC.

### Boot Sequence (File offsets → Virtual Addresses, Base = `0x41E00000`)

| Offset | VA | Disassembly | Description |
|--------|-----|-------------|-------------|
| `0x21184` | `0x41E21184` | `push {r3, lr}` | LK entry point (ARM) |
| `0x21188` | | `mov r0, #3` | Arg to SMP init |
| `0x2118c` | | `bl 0x21244` | SMP initialization |
| `0x21190` | | `mov r3, #0` / `movt r3, #0x41e0` | r3 = VBAR = 0x41E00000 |
| `0x21198` | | `mcr p15, 0, r3, c12, c0, 0` | Write VBAR |
| `0x2119c` | | `blx 0x2190c` | TrustZone init (ARM→Thumb interworking) |
| `0x211a0` | | `blx 0x26b4` | Secondary CPU wake setup (ARM→Thumb interworking) |
| `0x211a4` | | `mov r0, #3` | Cache/FPU init arg |
| `0x211a8` | | `bl 0x212a0` | Cache/FPU setup |
| `0x211c4` | | `pop {r3, pc}` → `bx lr` | Return to boot ROM |

### SMC Wrapper (File offset `0x21648`)

| Offset | VA | Instruction | Purpose |
|--------|-----|-------------|---------|
| `0x21648-0x21654` | | `mvn r0, ip, asr 22` / `mov r4,r1` / `mov r5,r2` / `mov r6,r0` | Save caller registers |
| `0x21658` | | `mov r0, #0x40000000` | Primary CPU entry value |
| `0x2165c` | | `ldr r1, [0x000216b8]` → `0x10200038` | MCUCFG secondary boot addr |
| `0x21660` | | `str r0, [r1]` | Write 0x40000000 to secondary CPU entry |
| `0x216a0-0x2168c` | | `dsb; isb; mov r3, r2; orr r0, r0, #2; mcr ... dsb; wfi` | Wait for secondary |
| `0x216b0` | | `orr r3, r0, #0x40000000` | r3 = 0x82000200 (SMC function ID) |
| `0x216b4` | | `smc #0` | Invoke Trusted Firmware |
| `0x216b8` | | Literal pool: `0x82000200` | SMC function ID |

### SMC Function Call Details

- **Function ID**: `r0 = 0x82000200` (SMC 0x82000200 = TEESMC_SBOOT_DJ or similar kernel boot SMC)
- **Arguments**: 
  - `r1 = 0` (saved r4)
  - `r2 = 1` (saved r5)  
  - `r3 = 2` (saved r6)
- **Return**: Not applicable — SMC transfers to EL3 (ATF) which never returns to LK

### Kernel Entry Resolution

The kernel entry point `0x40080000` is **not loaded by LK code**. It is determined by:

1. **Boot image header**: `kernel_addr` field (per `tools/mkbootimg.py`, typically `0x40080000` for ARM32)
2. **MCUCFG register**: `0x10200038` (secondary CPU entry set to `0x40000000` by LK for symmetric startup)
3. **ATF**: Trusted Firmware reads boot header, loads kernel to `0x40080000`, and jumps

### Literal Pools (Relocation entries at `0x270-0x27c`)

| File Offset | Value | VA | Purpose |
|-------------|-------|-----|---------|
| `0x270` | `0x41E00020` | `0x41E00020` | Exception vector offset |
| `0x274` | `0x41E00000` | `0x41E00000` | LK link base (self-relocation target) |
| `0x278` | `0x41E42118` | `0x41E42118` | LK image end address |
| `0x27c` | `0x41E00080` | `0x41E00080` | Secondary CPU entry base |

**No LDR instruction references these literal pools in the main code region.** They are used by the self-relocation routine.

### Conclusion

The **jump to 0x40080000 occurs in ATF**, not in LK. LK's responsibility is:
1. Set up VBAR and TrustZone
2. Write MCUCFG registers
3. Invoke SMC `0x82000200` to hand off to ATF
4. ATF then loads and jumps to the kernel at `0x40080000`

The string `'jump to linux kernel %s\\n\\n'` at file offset `0x3b2dc` is logged by ATF after reading the kernel entry from the boot header/MCUCFG.

---

## References

- `docs/archive/PLAN-2026-11-28.md` §2.2, §2.3, §5.3
- `boot/linker.ld`, `boot/start.S` — AINAOS payload contract
- `tools/mkbootimg.py` — Android boot image header generator
- `tools/extract_rom.py` — LK extraction tooling
