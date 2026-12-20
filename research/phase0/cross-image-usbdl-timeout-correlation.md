# AINAOS — Plan of Action

**A bare-metal, assembly-language OS for the BLU Pure XL (MediaTek MT6795)**

Status: proposed plan, supersedes the Linux/Halium/Lineage direction in `README.md`  
Date: 2026-11-28  
Progress tracking: every work item below is a GitHub issue, grouped by phase
milestones. Start at the pinned **[TRACKER] AINAOS roadmap** issue (#74).  
Target device: BLU Pure XL / Gionee Elife E8 / Allview X2 Xtreme (MT6795, `gionee6795_lwt_l1`)  
Primary artifact: a bootable AArch64 assembly payload in the `boot` partition, growing into a complete small OS.

---

## 0. One-page summary

The repo's purpose has changed from "port Linux to the BLU Pure XL" to "write a small OS in AArch64 assembly that runs on the phone". That is a different project, with a different risk profile and a different first milestone.

**Priority Update (2026-12-08) — Demo-First Critical Path:**
All immediate engineering is directed toward a **fundable hardware demo ASAP**:
1. **Boot AINAOS on the BLU Pure XL** (UART0 + LK `fb_base` framebuffer + verified restore).
2. **Run a tiny on-device LLM daemon in the background** (requiring `CPACR_EL1.FPEN` / NEON context switching and >2 MB user slabs in `mmu.S`/`sched.S`).
3. **Load the Slab-Metro GUI & Action Harness** (Windows Phone Metro × Lumen OS 2 look and feel, specified in `docs/gui-spec.md` and GitHub `#117`), allowing user inputs to invoke the background LLM and execute OS/device actions.
4. **Post-Demo Full Phone Enablement:** Once the BLU boots the OS + background LLM + GUI Harness, enable all remaining phone hardware (Camera, Fingerprint `fpc1020`, WiFi `MT6630`, Modem/Phone, Audio, Sensors) via [`morluto/rea`](https://github.com/morluto/rea/) reverse engineering (`#119`) and Halium-style driver wrapping research (`#115`).

The strategy is:

1. **Keep the stock boot chain.** BROM → preloader → LK already initialises DRAM, eMMC, the PMIC, the panel and the modem. We replace only the `boot` partition payload. We never touch the preloader.
2. **Boot a minimal assembly payload at `0x40080000`.** LK loads it exactly like a Linux kernel: `kernel_addr = 0x40080000`, `ramdisk_addr = 0x44000000`, `tags = 0x4E000000`, page size 2048. The stock kernel is gzip-compressed with an appended DTB; our payload can be a raw flat binary with the same entry contract.
3. **Earn a debug channel before writing drivers.** UART3/UART0 first, then LK's framebuffer if it survives the jump, then LED/vibrator blink codes, then an eMMC log in the `expdb` partition, then USB.
4. **Build the OS in layers:** boot/panic → MMU/exceptions → GIC/timer → scheduler/shell → eMMC/GPT/filesystem → display → touch/power → userland → connectivity → radio/camera → the AINA model layer.
5. **Use the cache partition as a stage-2 loader.** Stage 1 lives in `boot` and loads stage 2 from `cache` (or `userdata`) at a fixed offset. This avoids reflashing `boot` for every iteration. `fastboot flash cache` + `fastboot reboot` is the target loop.
6. **Test the portable core in QEMU.** A `qemu-virt` HAL (PL011 UART, GIC, RAM) lets the scheduler, filesystem, shell and userland be developed and CI-tested without the phone.
7. **Be honest about scope.** A usable PDA (shell, files, clock, notes, calculator, display, touch) is a 6–9 month full-time project, 12–18 months part-time. Calls/SMS/LTE, camera and a useful on-device LLM are separate research programmes. The BLU is the tuition device; the pitch's 3B-at-25-tok/s claim belongs on later NPU silicon.

The first 12 weeks should produce the three artifacts promised in `pitch.md`:

- a booting assembly kernel with a real hardware log;
- an interactive shell running on the phone;
- a public, reproducible bring-up write-up and video.

---

## 1. What the repo says, and what is still true

### 1.1 Document inventory

| File / folder | What it contributes | Status for the new plan |
|---|---|---|
| `README.md` | Device specs, original Linux goal, constraints, roadmap | Device facts still valid; goal superseded |
| `general.md` | Golden rule (never flash preloader), NVRAM backup, TWRP, readback | Still the safety bible, with corrections below |
| `pitch.md` | Thesis: model-as-resident, BLU as tuition device, milestones, kill criteria, business model | Still the "why"; Phase 9 maps to it |
| `readme` | Empty file | Ignore/remove later |
| `blu-xl/` | Linux device-tree bring-up: DTS, scatter, firmware blobs, camera libs, defconfig, scripts, AGENTS.md | Freeze as hardware reference; several facts are wrong |
| `AINAOS - ChatGPT/stock-config-20261104-010742/` | Correct partition table and `ueventd` reference | Keep as `docs/reference/`; best partition truth |
| `STUFF/` | Drivers, SP Flash Tool versions, platform-tools, ROMs, kernel/baseband source zips, mtkclient and rabbit R1 notes | Untracked toolkit; contains the missing `lk.bin` and correct scatter |
| `STUFF/ROMS/*` | Gionee E8, Allview X2 Xtreme, BLU ROMs | Source of `lk.bin`, preloader, logo, correct scatter |
| `STUFF/MTK SOURCE CODE/MT6795.kernel-master.zip` | 3.10.72 kernel source, but for `lcsh6795_lwt_cu` | Reference only; not the exact board source |
| `STUFF/MTK SOURCE CODE/MediaTek-HelioX10-Baseband-master.zip` | Baseband source | Reference for the far-future modem work |
| `STUFF/mtkclient_README-USAGE.md...html` | mtkclient commands: dump, write, peek/poke, seccfg unlock | Use for backup and fast writes |
| `STUFF/rabbit_r1_boot_notes...html` | Generic MTK boot-chain notes (BROM, preloader, LK, ATF, DA) | Useful mental model, not device-specific |
| `STUFF/Huawei Buffer Overflow...html` | BootROM USB attack background | Context for BROM/DA recovery, not needed now |
| `STUFF/vivo2027_specs.md` | Unrelated vivo Y20i specs, includes IMEIs | Do not publish; keep out of git |

### 1.2 Contradictions and corrections — read before flashing

| Claim in repo | Evidence | Action |
|---|---|---|
| Scatter: `boot 0x1800000`, `system 0x2800000` | Device GPT, `Allview_post-OTA_partitions.txt`, and Gionee E8 scatter all say `boot 0x1d20000`, `system 0x6800000` | **Fixed:** old file renamed `WRONG-DO-NOT-USE`; use `device/blu-pure-xl/scatter.txt` |
| Panel is `r63417_fhd_dsi_vdo` | LK and stock kernel contain only `gn_smd_s6e3ha0_wqhd`; the phone is 1440×2560 QHD AMOLED | **Fixed:** `lk_missing.txt` rewritten; target S6E3HA0 |
| Readback length `0xE9000000` is "all 64GB" | That is ~3.9 GB. The partition table ends near `0xE8F800000` (~62.5 GB) | Compute the real eMMC size; dump in chunks or use `mtkclient rf` |
| TWRP 2.8.6.0 (`d802`) is known-good | `d802` is LG G2 | Do not flash; test `twrp-3.1.0-0-x2xtreme.img` or build TWRP for this board |
| RAM is 2 GB | **Resolved on device 2026-11-30:** `/proc/iomem` shows System RAM `0x40000000–0xEBFFFFFF` (2.69 GiB visible), which is past the 2 GiB boundary at `0xC0000000`; `MemTotal` is 2,775,776 kB (2.65 GiB usable). This is the **3 GB** variant. The "488 MB" DTB value is a placeholder | Corrected: 3 GB nominal, ~2.69 GiB visible to Linux; treat `0x40000000+` as DRAM, but only use memory confirmed free (see §2.5) |
| `blu-xl` kernel source is the board source | Zip is `lcsh6795_lwt_cu`; stock kernel is `gionee6795_lwt_l1` and uses a panel driver absent from the zip | Treat as reference; find the exact tree or reverse the stock binary |
| `AGENTS.md`: goal is mainline Linux + Alpine | Superseded | Archive; update instructions |
| Blobs and IMEIs are safe to commit | `blu-xl/firmware`, `docs/reference/*.so`, `STUFF/vivo2027_specs.md` | Keep proprietary blobs and IMEIs out of git |

### 1.3 What "assembly language OS" means here

- The **runtime** (boot, kernel, drivers, filesystem, shell, userland) is hand-written AArch64 assembly (GAS syntax, `.S` files, macros).
- **No C in the kernel.** Python is allowed for build tooling, table generation, packaging, log decoding and tests.
- If a driver needs a large register table (DSI init sequences, font bitmaps, GPIO maps), a Python generator may emit assembly tables. The shipped runtime is still assembly.
- A CI check enforces this: no `.c` files under `boot/`, `kernel/`, `drivers/`, `fs/`, `user/`.

If the bare-metal path is blocked by the boot chain for more than the timebox, the fallback is a **temporary** Linux kernel + assembly init as a scaffold, clearly labelled as such. It is not the product and does not satisfy the thesis.

---

## 2. Ground truth captured from the stock firmware

### 2.1 Device and boot chain

```
BROM (in SoC, AArch32)
  └─ preloader (eMMC boot0, 0x40000, AArch32)
       ├─ DRAM init, PMIC, charging, logo
       ├─ loads LK, TEE/ATF, modem firmware
       └─ LK (little kernel, eMMC user area at 0x1cc0000, 0x60000)
            ├─ fastboot (confirmed strings)
            ├─ initialises display / panel (`gn_smd_s6e3ha0_wqhd`)
            ├─ appends `lcm=<n>-<name>` to the kernel cmdline
            └─ loads boot.img to 0x40080000 and jumps
                 └─ our AINAOS payload (AArch64, EL1/EL2)
```

Stock Android 5.1, kernel `3.10.72+`, built 2015-09-16, GCC 4.9, build path `.../android_mtk_l6795_lwt_mp4/branches/branch_oversea_gbl5805_t5175_rel/...`, board `gionee6795_lwt_l1`.

### 2.2 Stock `boot.img` parsed (BLU stock ROM)

| Field | Value | Meaning |
|---|---|---|
| magic | `ANDROID!` | Standard Android boot header |
| kernel_size | `0x629DA1` (6,462,881) | gzip-compressed kernel + appended DTB |
| kernel_addr | `0x40080000` | LK jumps here |
| ramdisk_size | `0xD9001` (888,833) | gzip cpio ramdisk |
| ramdisk_addr | `0x44000000` | Matches stock `initrd=0x44000000` |
| second_size / addr | `0` / `0x40F00000` | Unused |
| tags_addr | `0x4E000000` | Legacy field; arm64 uses DTB |
| page_size | `2048` | Header page |
| dt_size | `0` | DTB is appended inside the kernel area, not a separate field |
| name | `1442413460` | Build timestamp |
| cmdline | `bootopt=64S3,32N2,64N2` | MTK boot option; LK appends `lcm=...` at runtime |

The kernel decompresses to a 14.86 MB image. The appended DTB is at file offset `0x623888`, size `0x6D19` (27,929 bytes), and matches `blu-xl/docs/reference/stock_boot.dts`.

**Implication for AINAOS:** we can put a raw, uncompressed AArch64 payload at offset 2048, set `kernel_size` to its length, keep the same addresses and page size, set `ramdisk_size=0`, and optionally append the stock DTB for compatibility. LK does not need to decompress anything; it just loads and jumps. The entry contract still needs to be confirmed by disassembling LK's `boot_arm64` (Phase 1).

### 2.3 Panel, display and LK facts

Strong evidence from both `lk.bin` and the stock kernel image:

- Only panel driver string: **`gn_smd_s6e3ha0_wqhd`**.
- LK prints `[LCM], name`, `[LCM] resolution`, `[LCM] DSI Mode: CMD_MODE`, `videolfb - fb_base`, `videolfb - vram`, `videolfb - lcmname`.
- LK appends the cmdline fragment `%s lcm=%1d-%s`, i.e. `lcm=1-gn_smd_s6e3ha0_wqhd`.
- LK has a framebuffer (`videolfb`) and may leave the panel initialised when it jumps.
- LK's default console string is `console=ttyMT3,921600n1`; the Android kernel cmdline uses `console=ttyMT0`.
- LK has fastboot: `=> FASTBOOT mode...`, `fastboot: processing commands`, `oem append-cmdline`, `oem reboot-recovery`.

**Implication:** the first display milestone may be as simple as finding LK's `fb_base` and writing pixels, before implementing any DSI code. That is a top-priority experiment.

### 2.4 Partition table (device truth)

From `AINAOS - ChatGPT/stock-config-20261104-010742/partitions.txt`, corroborated by the Gionee E8 scatter and Allview post-OTA table:

| Name | Start | Size | Notes |
|---|---|---|---|
| pgpt | `0x0` | `0x80000` | Protective GPT |
| proinfo | `0x80000` | `0x300000` | Product info / serial |
| nvram | `0x380000` | `0x500000` | **IMEI / radio calibration — back up** |
| protect1 | `0x880000` | `0xA00000` | Protected |
| protect2 | `0x1280000` | `0xA00000` | Protected |
| seccfg | `0x1C80000` | `0x40000` | Bootloader lock state |
| lk | `0x1CC0000` | `0x60000` | Little kernel |
| boot | `0x1D20000` | `0x1000000` | Our payload lives here (16 MB) |
| recovery | `0x2D20000` | `0x1000000` | TWRP candidate |
| secro | `0x3D20000` | `0x600000` | Security |
| para | `0x4320000` | `0x80000` | Boot parameters |
| logo | `0x43A0000` | `0x800000` | Boot logo |
| frp | `0x4BA0000` | `0x100000` | Factory reset protection |
| expdb | `0x4CA0000` | `0xA00000` | **Crash/expdb log — useful debug sink** |
| tee1 | `0x56A0000` | `0x500000` | TrustZone / ATF |
| tee2 | `0x5BA0000` | `0xC60000` | TrustZone / ATF |
| system | `0x6800000` | `0xB3800000` | Stock Android (2.8 GB) |
| cache | `0xBA000000` | `0x1A800000` | **Stage-2 staging area (424 MB)** |
| userdata | `0xD4800000` | `0xDB9F80000` | ~55 GB on 64 GB model |
| flashinfo | `0xE8E780000` | `0x1000000` | Reserved |
| sgpt | `0xE8F780000` | `0x80000` | Secondary GPT |

Notes:
- The Gionee E8 32 GB scatter sets `userdata` size to `0x60000000`; the BLU 64 GB unit has more. Only flash named partitions; do not rely on a single userdata size.
- The old `blu-xl/stock` scatter does **not** match this table. It has been renamed `MT6795_Android_scatter.WRONG-DO-NOT-USE.txt`. The correct one is `device/blu-pure-xl/scatter.txt`.
- `mmcblk0p2` is `nvram`. Back it up before anything else.

### 2.5 MMIO map (verified from the stock DTB)

| Block | Base | Size | Use |
|---|---|---|---|
| UART0 | `0x11002000` | 0x1000 | Android kernel console (`ttyMT0`) |
| UART1 | `0x11003000` | 0x1000 | Secondary |
| UART2 | `0x11004000` | 0x1000 | Secondary |
| UART3 | `0x11005000` | 0x1000 | **LK console candidate (`ttyMT3`)** |
| GPIO | `0x10005000` | 0x1000 | Pinmux / GPIO |
| EINT | `0x1000B000` | 0x1000 | External interrupts (touch = EINT 6) |
| PMIC wrapper | `0x1000D000` | 0x1000 | MT6397 access |
| TOPRGU | `0x10007000` | 0x1000 | Watchdog / reset |
| APXGPT | `0x10008000` | 0x1000 | GPT timer |
| CPUXGPT | `0x10002000` | 0x1000 | CPU timer |
| GIC distributor | `0x10221000` | 0x1000 | GIC-400 |
| GIC CPU interface | `0x10222000` | 0x1000 | GIC-400 |
| MSDC0 | `0x11230000` | 0x10000 | eMMC |
| MSDC1 | `0x11240000` | 0x10000 | SD card |
| I2C0 | `0x11007000` | 0x1000 | Bus 0 |
| I2C1 | `0x11008000` | 0x1000 | Bus 1 (touch likely) |
| I2C2 | `0x11009000` | 0x1000 | Bus 2 |
| I2C3 | `0x11010000` | 0x1000 | Bus 3 |
| I2C4 | `0x11011000` | 0x1000 | Bus 4 (AK4375 codec at 0x10) |
| DISP / MMSYS | `0x14000000` | 0x1000 | Display subsystem |
| DISP_OVL0 | `0x1400C000` | 0x1000 | Overlay |
| DISP_RDMA0 | `0x1400E000` | 0x1000 | Read DMA |
| DISP_WDMA0 | `0x14011000` | 0x1000 | Write DMA |
| DISP_COLOR0 | `0x14013000` | 0x1000 | Color |
| DISP_AAL | `0x14015000` | 0x1000 | Adaptive ambient light |
| DISP_GAMMA | `0x14016000` | 0x1000 | Gamma |
| DISP_MERGE | `0x14017000` | 0x1000 | Merge |
| DISP_SPLIT0 | `0x14018000` | 0x1000 | Split |
| DISP_UFOE | `0x1401A000` | 0x1000 | UFOE |
| DSI0 | `0x1401B000` | 0x1000 | MIPI DSI host |
| DISP_PWM0 | `0x1401E000` | 0x1000 | Backlight PWM |
| DISP_OD | `0x14023000` | 0x1000 | Overdrive |
| MIPI_TX0 | `0x10215000` | 0x1000 | DSI PHY |
| SMI_COMMON | `0x14022000` | 0x1000 | Smart memory interface |
| USB0 | `0x11200000` | 0x10000 | MUSB/OTG |
| AUDIO | `0x11220000` | 0x1000 | Audio subsystem |
| KEYPAD | `0x10010000` | 0x1000 | Keys |

Other useful facts:
- CPU release address (legacy `mt-