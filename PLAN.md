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
- CPU release address (legacy `mt-boot`): `0x40000200`.
- PSCI node: `method = "smc"`, `cpu_on = 0x84000003`, `cpu_off = 0x84000002`, `cpu_suspend = 0x84000001`.
- Modem/CCCI reserved region: 66 MB (`0x4200000`), 32 MB alignment, anywhere in `0x40000000–0x100000000`. **Discover the actual address and avoid it.**
- Touch EINT = 6; DSI TE EINT = 107; MSDC1 insert EINT = 1; WiFi EINT = 4.

### 2.6 Toolchain state on this machine

| Tool | State |
|---|---|
| WSL Ubuntu 22.04 | Present, currently stopped |
| `gcc`, `make`, `python3`, `dtc`, `mkbootimg`, `lz4`, `xxd`, `git` | Present in WSL |
| `aarch64-linux-gnu-gcc` | **Missing** — install `gcc-aarch64-linux-gnu` |
| `qemu-system-aarch64` | **Missing** — install `qemu-system-arm` |
| `simg2img`, `abootimg` | Missing — install `android-sdk-libsparse-utils`, `abootimg` |
| Windows `adb` | Present at `C:\Program Files\platform-tools\adb.exe` |
| SP Flash Tool | Present in `STUFF/TOOLS/RECOMMENDED/` (5.1515, 5.1616, 5.1640, 5.2136) |
| mtkclient | Source zip present; install/verify separately |
| USB drivers | Present in `STUFF/DRIVERS/` (VCOM, CDC, auto-installers, UsbDk) |

---

## 3. What we are building

### 3.1 Definition of done

**v0.1 — Hello, silicon**
- Payload boots from `boot` partition.
- Prints a banner and a heartbeat on a real hardware channel (UART or framebuffer or LED).
- Panics cleanly on a forced exception.
- Stock boot/recovery restore is proven.

**v0.2 — Shell**
- MMU and caches enabled.
- Exception vectors with register dump.
- GIC + ARM generic timer + tick.
- Cooperative then preemptive scheduler.
- UART shell with `help`, `echo`, `peek`, `poke`, `reboot`, `poweroff`.

**v0.3 — Storage and fast loop**
- eMMC PIO read/write.
- GPT parser and partition list.
- Stage 1 loads stage 2 from `cache`.
- `fastboot flash cache` + `fastboot reboot` iteration works.
- Optional AINA-FS on `cache`/`userdata`.

**v0.4 — Display**
- Panel on (reuse LK framebuffer first; own DSI init if needed).
- 1440×2560 framebuffer console, 8×16 font, double buffer.
- Backlight control.

**v0.5 — PDA**
- Touch input, volume/power keys.
- Battery/charging status.
- Clock, notes, calculator, file browser, settings.
- Suspend/resume or at least screen-off.

**v0.6 — Userland**
- EL0 user mode, syscalls, per-process address spaces.
- ELF64 loader or a documented flat-binary format.
- Shell utilities, text editor, simple GUI toolkit.

**v0.7 — Connectivity**
- USB device serial and mass-storage/fastboot-like protocol.
- WiFi (MT6630) and Bluetooth, if time allows.

**v1.0 — AINA (Funding Demo MVP -> Full Phone)**
- **Demo MVP (Immediate Priority):** Boot AINAOS on BLU Pure XL, run a tiny on-device LLM daemon in the background, and load the **Slab-Metro GUI + Action Harness** (`docs/gui-spec.md`, GitHub `#117`) so user inputs drive OS/device actions via the LLM.
- **Post-Demo Full Phone:** Enable Camera (24 MP/8 MP), Fingerprint (`fpc1020`), WiFi (`MT6630`), Audio (`AK4375`), Sensors, and Phone/Modem (`CCCI`) via `morluto/rea` reverse engineering (`#119`) and/or Halium-style driver wrapping research (`#115`), wired behind the GUI Harness capability registry.
- Reproducible builds, no telemetry, documented threat model.
- Public bring-up write-up and demo video.

### 3.2 Non-goals for the Demo MVP (Deferred to Post-Demo, not dropped)

- Android app compatibility (unless Halium-style driver wrapping `#115` is adopted for specific vendor HALs post-demo).
- 3B-parameter inference at 25 tok/s on the BLU — physically implausible on a 2.0 GHz A53 with no NPU; that claim belongs on later hardware.
- Camera (24 MP ISP), Fingerprint (`fpc1020`), WiFi, and Cellular calls/SMS/LTE are **deferred until after the Demo MVP** (boot + background LLM + GUI Harness) is running on the phone, then tackled via `morluto/rea` RE (`#119`) and Halium-wrapping research (`#115`). Keep the kernel MMU/syscall/IPC/capability design general enough now so these peripherals plug in without rewriting the OS core.

### 3.3 Design principles

1. **Smallest thing that boots.** Every phase must leave a bootable, restorable device.
2. **One new hardware block per commit.** Matches the existing `AGENTS.md` discipline.
3. **Log before you drive.** No driver without a way to see its failures.
4. **Assembly, but readable.** Macros, named constants, one module per file, comments with register sources.
5. **No hidden state.** Document every MMIO address and every magic value with its source (DTB, kernel source, LK disassembly, experiment).
6. **Reproducible.** Pinned toolchain, deterministic linker script, hash the output, record the commit.
7. **Reversible.** Keep stock `boot.img`, `recovery.img`, `lk.bin`, NVRAM and a full dump. Never touch `preloader`.
8. **No blobs in git.** Firmware stays local or in LFS with a clear licence note; IMEI/NVRAM never leaves the device.

### 3.4 Architecture

```
+-------------------------------------------------------------+
| user/        init (PID 1) | shell | apps | AINA model        |
+-------------------------------------------------------------+
| syscall ABI  svc #0, x8 = number, x0-x5 args                |
+-------------------------------------------------------------+
| kernel/      sched | mm | irq | timer | panic | log | lib    |
+-------------------------------------------------------------+
| drivers/     uart | gic | mmc | disp | i2c | touch | pmic    |
|              usb | audio | wifi | ccci (later)               |
+-------------------------------------------------------------+
| platform/    mt6795 (real) | qemu-virt (test)                 |
+-------------------------------------------------------------+
| boot/        entry.S | vectors.S | linker.ld | packer        |
+-------------------------------------------------------------+
```

- **Monolithic kernel, single address space at first.** Simpler in assembly; user mode and per-process page tables come later.
- **HAL boundary.** `platform/mt6795` provides `uart_putc`, `timer_init`, `gic_init`, `mmc_*`, `disp_*`; `platform/qemu-virt` provides the same API for CI.
- **No libc.** A small `lib/` provides `memcpy`, `memset`, `strlen`, `printf`-lite, `crc32`, `delay`.
- **No dynamic allocation in early boot.** Static arenas; a page allocator and free-list come in Phase 2/3.

### 3.5 Boot flow and memory map

Proposed layout for v0.1–v0.3 (all physical, identity-mapped):

| Range | Use | Notes |
|---|---|---|
| `0x00000000–0x0FFFFFFF` | BROM/SRAM/reserved | Do not touch |
| `0x10000000–0x1FFFFFFF` | Device MMIO | Identity map, Device-nGnRnE |
| `0x40000000–0x4007FFFF` | Reserved (LK/ATF handoff) | Avoid |
| `0x40080000–0x40EFFFFF` | AINAOS stage 1 code/rodata/data | Loaded by LK |
| `0x40F00000–0x40FFFFFF` | CPU0 stack (grows down) | 1 MB |
| `0x41000000–0x43FFFFFF` | Heap / page allocator | 48 MB |
| `0x44000000–0x447FFFFF` | Stage-2 archive / ramdisk area | Stock ramdisk address |
| `0x44800000–0x47FFFFFF` | Reserved for CCCI/modem | **Discover actual range** |
| `0x48000000–0x4FFFFFFF` | Framebuffer (single/double) | 1440×2560×4 ≈ 14.7 MB each |
| `0x50000000–0x5FFFFFFF` | Userland / page cache | Later |
| `0x60000000+` | Free / future | RAM extends to `0xEBFFFFFF` (see below) |

The RAM size is now known from the device (`/proc/iomem`, 2026-11-30):

- `System RAM` `0x40000000–0xEBFFFFFF` — 2.69 GiB visible to Linux.
- `System RAM` `0xF0200000–0xF1FBFFFF` — a further ~30 MiB above the reserved gap.
- `MemTotal` 2,775,776 kB (2.65 GiB) — the rest is kernel/reserved overhead.
- Nominal DRAM is 3 GB: the map extends past the 2 GiB boundary at `0xC0000000`.
  MTK reserves the top of DRAM (modem, TEE, and the `0xEC000000–0xF01FFFFF` gap)
  before Linux sees it.

Until the exact modem/TEE carve-out is known, stay below `0x48000000` and do
not write above `0x44000000` except for the stage-2 archive.

**SMP:** start single-core. Use PSCI `CPU_ON` for secondaries; if it fails, use the `mt-boot` release address `0x40000200`. Secondary stacks at `0x40E00000`, `0x40D00000`, etc. Keep secondaries parked until the scheduler is ready.

### 3.6 Kernel ABI and core structures

- **Calling convention:** AAPCS64 internally; syscalls use `svc #0`, `x8` = syscall number, `x0–x5` = args, return in `x0`.
- **Task context:** `x19–x28`, `x29`, `x30`, `sp`, `elr`, `spsr`, `ttbr0`, `tpidr_el0`, plus **FP/SIMD (`q0–q31`, `fpsr`, `fpcr`)** with `CPACR_EL1.FPEN` enabled at boot (required for NEON LLM inference and anti-aliased GUI rendering; `#118`).
- **Memory windows:** Extend beyond the initial 2 MB per-task slab (`USER_SLAB_SIZE = 0x200000`) to support multi-megabyte allocations for LLM weights/KV cache and 1440×2560 framebuffers (`~14.7–29.5 MB`).
- **Syscalls:** `exit`, `write`, `yield`, `peek`, `poke`, `read`, `sleep`, `getpid`, `time` (implemented), plus `mmap`/`shm_map`, `fb_info`, `fb_flush`, `input_read`, and `ipc_send`/`ipc_recv` for GUI Harness ↔ background LLM ↔ device capabilities (`#118`).
- **Files:** AINA-FS with 4 KB blocks, inodes, direct/indirect blocks, directories, free bitmap; optional journal later.
- **Executables:** start with a flat `AINA` binary (`magic`, `version`, `entry`, `text_size`, `data_size`, `bss_size`, `crc32`); add ELF64 later.
- **Boot archive:** a simple `ustar` tar or a custom table appended to the kernel payload; parsed in assembly. This gives an in-RAM userland before the filesystem exists.

### 3.7 Build system

- `make` targets:
  - `make` — build the ELF/flat binary for MT6795.
  - `make qemu` — build the QEMU-virt variant and run it.
  - `make bootimg` — package `boot.img` with the correct header.
  - `make flash` — `fastboot flash boot` or `mtkclient w boot`.
  - `make stage2` — build and flash the stage-2 blob to `cache`.
  - `make log` — decode the expdb log.
  - `make size` — enforce the size budget.
  - `make test` — host tests + QEMU smoke test.
- Toolchain: `aarch64-linux-gnu-gcc` + `ld` + `objcopy`; optionally LLVM. Pin the version in `docs/toolchain.md` and a Dockerfile.
- Linker script: `. = 0x40080000;` with `.text`, `.rodata`, `.data`, `.bss`, and a symbol `__aina_end`.
- Packer: Python script writes the Android boot header, payload, optional DTB, pads to page size; verifies the header and prints a summary.
- Size budget: stage 1 ≤ 1 MB; full OS with archive ≤ 8 MB initially; boot partition limit 16 MB. CI fails if exceeded.

### 3.8 Debug channels, in order of preference

1. **UART3 (`0x11005000`)**, then UART0 (`0x11002000`), at 921600 8N1. LK's default console is `ttyMT3`; the Android kernel uses `ttyMT0`. Probe both.
2. **LK framebuffer.** Find `fb_base` from LK disassembly or by dumping the DTB/ATAG; if the panel stays on, draw a text banner. This may be the fastest visible channel.
3. **LED/vibrator blink codes.** Minimal GPIO/PMIC init; encode panic codes as blink patterns. Useful when UART and display are unavailable.
4. **eMMC `expdb` log.** Once the eMMC driver works, write a structured log at a fixed offset (e.g., `expdb + 8 MB`) with a magic header and CRC; read it back with TWRP/SPFT/mtkclient.
5. **USB serial (MUSB).** Later, but it unlocks a fast, cable-only debug loop.

Every log line should include a monotonic timestamp, a subsystem tag, and a level. Panic output should include ESR/FAR/ELR/SPSR and a stack dump.

---

## 4. Phase plan

Estimates are full-time weeks for one experienced systems developer; multiply by 2–3 for evenings/weekends. Each phase has a timebox and an exit criterion. Do not start the next phase until the exit criterion is met or a deliberate pivot is recorded.

### Phase 0 — Safety, truth capture, and repo pivot (week 1)

**Goal:** make the device recoverable and capture the real hardware facts before changing anything.

Tasks:
1. Stop and record the current repo state (`git status`, commit hash).
2. Back up:
   - NVRAM: `adb shell dd if=/dev/block/mmcblk0p2 of=/sdcard/nvram.img`, pull, hash, two copies.
   - `boot`, `recovery`, `lk`, `seccfg`, `proinfo`, `protect1/2`, `secro`, `tee1/2`, `logo`, `para`, `frp`, `expdb` via TWRP `dd` or mtkclient.
   - Full user-area dump with `mtkclient rf` if disk space allows; otherwise dump the critical partitions and a full dump later.
   - Compute the real eMMC size (`/sys/block/mmcblk0/size`, `blockdev --getsize64`) and record it. Do not trust `0xE9000000`.
3. Capture stock truth from a booted Android (adb):
   - `/proc/cmdline`, `/proc/meminfo`, `/proc/partitions`, `/proc/interrupts`, `/proc/device-tree/*`, `dmesg`, `getprop`.
   - `ls -l /dev/block/platform/mtk-msdc.0/by-name`, `/sys/class/graphics/fb0/*`, `/sys/class/backlight/*`, `/sys/bus/i2c/devices/*/name`, `/proc/bus/input/devices`, `/sys/kernel/debug/gpio`, `/sys/kernel/debug/pinctrl/*`.
   - `dmesg | grep -i -E 'lcm|panel|touch|goodix|ft5|ccci|md1|memory|dram|psci'`.
   - `getevent -l` while touching the screen, to identify the touch controller.
4. Extract the boot chain from the Gionee E8/BLU ROMs:
   - `lk.bin` (271,128 bytes), `preloader_gionee6795_lwt_l1.bin`, `MT6795_Android_scatter.txt`, `boot.img`, `logo.bin`.
   - Verify the scatter matches the device GPT; replace the repo's wrong scatter.
5. Disassemble `lk.bin` enough to find:
   - the ARM64 boot entry contract (`boot_arm64`);
   - the framebuffer base (`videolfb - fb_base`);
   - the panel init call and the `lcm=` string construction;
   - fastboot entry conditions and supported commands.
6. Set up the toolchain in WSL:
   ```bash
   sudo apt update
   sudo apt install -y build-essential gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu \
     qemu-system-arm device-tree-compiler android-sdk-libsparse-utils abootimg python3-pip
   pip3 install --user pyelftools
   ```
7. Create the new repo skeleton (see §6), add `.gitignore` rules for blobs, and add the direction banner to `README.md`.
8. Write `docs/bringup-log.md` with the first entry: device serial, stock build, backup hashes, eMMC size, open questions.
9. Verify restore: flash the stock `boot.img` back (or confirm the known-good `boot.emmc.win`), boot Android, confirm NVRAM/IMEI still present.
10. Only after restore is proven, proceed.

**Deliverables:** backups with hashes, `docs/hardware/` truth file, corrected scatter, disassembled LK notes, working toolchain, repo skeleton.

**Exit criteria:** device boots stock Android after a test flash; NVRAM backup verified; correct scatter in the repo; `aarch64-linux-gnu-gcc` and `qemu-system-aarch64` work.

**Timebox:** 5 working days. If backups cannot be completed, stop.

---

### Phase 1 — Hello, silicon (weeks 1–2)

**Goal:** prove that LK will load and jump to our own AArch64 code, and that we can see it.

Tasks:
1. Write `boot/start.S`:
   - 64-byte entry header compatible with the stock kernel (branch + text offset + optional `ARM\x64` magic).
   - Set up a stack, save `x0` (DTB pointer), clear BSS, set `VBAR_EL1`, enable FP/SIMD (`CPACR_EL1`), park secondaries.
   - Detect `CurrentEL`; if EL2, configure `HCR_EL2`, `CNTHCTL_EL2`, `CPTR_EL2`, set `VBAR_EL2`, and drop to EL1 via `errc`/`eret`; if EL3, configure `SCR_EL3` and drop.
   - Jump to `kmain`.
2. Write `drivers/uart_mtk.S`:
   - Probe UART3 then UART0 at 921600; if no output, try 115200 and 57600.
   - Poll `LSR` bit 5 for TX ready; write `THR`.
   - Implement `uart_putc`, `uart_puts`, `uart_puthex`, `uart_printf` (minimal).
3. Write `kernel/panic.S` and `boot/vectors.S`:
   - 2 KB-aligned vector table, 16 entries.
   - Save x0–x30, ELR, SPSR, ESR, FAR; print a panic banner; halt.
   - Add a deliberate `brk #0` test command.
4. Write `tools/mkbootimg.py`:
   - Read the stock header as a template.
   - Replace the payload, set `kernel_size`, zero the ramdisk, keep addresses/page size/tags.
   - Append the stock DTB (optional) and pad to 2048.
   - Print a header summary and SHA-256.
5. Build a payload that prints `AINAOS v0.1` and a heartbeat every second, then optionally reboots via PSCI `SYSTEM_RESET`.
6. Flash with the safest available method:
   - Try `adb reboot bootloader` / Vol-Up+Power → `fastboot devices`.
   - If fastboot works: `fastboot flash boot boot.img`, `fastboot reboot`.
   - If not: `mtkclient w boot boot.img`, `mtkclient reset`.
   - Last resort: SP Flash Tool with only `boot` checked, correct scatter, preloader unchecked.
7. Observe: UART3/UART0, then LK framebuffer, then LED blink.
8. If LK rejects the payload, test:
   - a standard ARM64 Image header with `ARM\x64` magic;
   - a gzip-compressed payload (LK may expect a compressed kernel);
   - a payload that is the stock kernel with a single patched instruction (to prove patching works);
   - `fastboot boot boot.img` if supported;
   - `seccfg unlock` via mtkclient.
9. Record every attempt in `docs/bringup-log.md` with the exact image hash and result.

**Deliverables:** `boot/`, `drivers/uart_mtk.S`, `kernel/panic.S`, `tools/mkbootimg.py`, first bootable payload, log.

**Exit criteria:** a self-built payload runs on the phone and produces a readable log/visible signal; stock restore still works.

**Timebox:** 2 weeks. If no log after 2 weeks, pivot to the LK framebuffer/LED channel or reconsider the boot entry (do not spend a month guessing).

---

### Phase 2 — Core kernel (weeks 3–5)

**Goal:** a real kernel with memory protection, interrupts, a timer, tasks, and a shell.

Tasks:
1. **MMU and caches.**
   - Build 2 MB block tables for `0x0–0x1_0000_0000`.
   - MAIR: Normal WB for RAM, Device-nGnRnE for MMIO.
   - TCR_EL1: 4 KB granule, 39-bit VA, inner-shareable WB.
   - Enable `SCTLR_EL1.M/C/I`, invalidate TLB, `dsb ish`, `isb`.
   - Add `mmu_map_device`, `mmu_map_ram`, `mmu_dump`.
2. **Exceptions.**
   - Full vector table, ESR/FAR decoding for common faults (alignment, translation, permission, undefined instruction, SVC).
   - Stack unwinder or at least a frame-pointer dump.
3. **GIC.**
   - GICD/GICC init at `0x10221000`/`0x10222000`.
   - Enable/disable IRQ, set priority, acknowledge/EOI.
   - Route UART RX and timer PPI.
4. **Timer.**
   - Read `CNTFRQ_EL0`; if zero, calibrate against UART and program it.
   - `CNTP_TVAL_EL0`, `CNTP_CTL_EL0`, PPI 30.
   - Tick counter, `udelay`, `msleep`, monotonic time.
5. **Scheduler.**
   - Kernel threads first: `task_create`, `task_exit`, `task_yield`, round-robin, sleep/wake.
   - Context switch in assembly; per-task stacks; idle task.
   - Optional SMP via PSCI `CPU_ON`; per-core run queues; spinlocks.
6. **Shell.**
   - Line editor, history, commands: `help`, `echo`, `uptime`, `tasks`, `mem`, `peek`, `poke`, `irq`, `panic`, `reboot`, `poweroff`.
   - `peek`/`poke` are the hardware exploration tools; guard them behind a `debug` flag.
7. **QEMU HAL.**
   - `platform/qemu-virt`: PL011 at `0x09000000`, GIC at `0x08000000`, RAM at `0x40000000`.
   - `make qemu` boots to the shell; CI smoke test checks for the prompt.
8. **CI.**
   - GitHub Actions: build, QEMU smoke test, size budget, no-C check, no-blob check.

**Deliverables:** `kernel/mm`, `kernel/irq`, `kernel/sched`, `kernel/syscall`, `kernel/lib`, `drivers/gic`, `drivers/timer`, QEMU HAL, shell.

**Exit criteria:** shell runs on the phone over UART; `tasks` shows at least two tasks; timer tick is stable; QEMU CI passes.

**Timebox:** 3 weeks.

---

### Phase 3 — Storage and the fast dev loop (weeks 5–8)

**Goal:** read/write eMMC, parse GPT, load stage 2 from `cache`, and stop reflashing `boot` for every change.

Tasks:
1. **eMMC driver (MSDC0, `0x11230000`).**
   - Clock/power init, card identification (CMD0/CMD8/ACMD41/CMD2/CMD3/CMD9/CMD7/CMD6/CMD13/CMD16).
   - PIO single-block read, then multi-block read, then write.
   - 8-bit bus and high-speed timing if stable; fall back to 4-bit/default.
   - Timeouts and error recovery; never write outside a requested range.
2. **GPT parser.**
   - Read LBA0/1/2, validate signature, parse 128 entries, UTF-16LE names, LBA ranges.
   - `part list`, `part find <name>`, `part read/write` (with confirmation).
   - Compare with `partitions.txt`; print a warning on mismatch.
3. **Stage 1/stage 2.**
   - Stage 1: entry, UART, eMMC, GPT, load stage 2 from `cache` offset 0 (or a fixed 1 MB offset), verify magic/CRC, jump.
   - Stage 2: the full OS.
   - `tools/stage2.py` builds and pads the blob; `make stage2` flashes it via fastboot (`fastboot flash cache stage2.img`).
4. **AINA-FS (minimum).**
   - Superblock, inode table, block bitmap, directories, direct/indirect blocks.
   - `mkfs`, `mount`, `ls`, `cat`, `write`, `rm`, `stat`.
   - Use `cache` or a file in `userdata` for the first filesystem.
5. **expdb log.**
   - Ring buffer in RAM; flush to `expdb + 8 MB` with magic, length, CRC.
   - `make log` reads it via TWRP `dd`/`adb pull` or mtkclient.
6. **Fastboot verification.**
   - `fastboot getvar all`, `fastboot flash cache`, `fastboot flash boot`, `fastboot reboot`.
   - Document the key combo and any `oem` commands that work.
7. **Backup/restore automation.**
   - `tools/backup.sh` dumps critical partitions with hashes.
   - `tools/restore.sh` restores them with confirmation.

**Deliverables:** `drivers/mmc_mtk.S`, `kernel/gpt.S`, `fs/ainafs`, `boot/stage1`, `boot/stage2`, `tools/stage2.py`, `tools/backup.sh`.

**Exit criteria:** `part list` matches the device table; stage 2 loads from `cache`; a code change can be deployed without touching `boot`; expdb log round-trips.

**Timebox:** 4 weeks. If eMMC init is unstable, use a single-block PIO read-only path and keep stage 2 in the boot image until it is fixed.

---

### Phase 4 — Display (weeks 8–14)

**Goal:** a readable framebuffer console on the 1440×2560 AMOLED.

This is the highest-risk phase. Attack it in this order:

1. **Reuse LK's framebuffer (best case).**
   - Find `fb_base`, `vram`, `fps` and the `videolfb` handoff from LK disassembly / a DTB dump.
   - After LK jumps, write a test pattern to `fb_base`; if the panel is still scanning, you have a display with zero DSI code.
   - Determine the pixel format (likely RGBA8888/BGRA8888), stride, and whether the buffer is single or double.
2. **If the panel is off, initialise it.**
   - Get the `gn_smd_s6e3ha0_wqhd` init sequence:
     - search other MT6795 trees (Gionee E8, Elephone P9000, LeTV Le1 Pro, Meizu MX5, Redmi Note 2/3) for the driver source;
     - or reverse the stock kernel's LCM driver struct and `init` function;
     - or capture the DSI traffic from LK/kernel with a logic analyser if hardware access allows.
   - Implement DSI host init (`DSI0 0x1401B000`), PHY (`MIPI_TX0 0x10215000`), panel command writes, TE handling (EINT 107), and backlight (`DISP_PWM0 0x1401E000`).
3. **Bring up the display pipeline.**
   - OVL0 → RDMA0 → DSI0 in command mode; or the simplest path the panel supports.
   - Configure SMI/IOMMU if required; start with physical contiguous buffers.
   - Solid colour, then gradient, then text.
4. **Framebuffer console.**
   - 8×16 font in rodata; 1440/8 = 180 columns, 2560/16 = 160 rows.
   - Scrolling, cursor, ANSI-ish colour (optional).
   - Double buffer + flush on demand; avoid tearing with TE or a simple timer.
5. **Backlight and power.**
   - PWM brightness, screen blank/unblank, panel suspend/resume.
6. **Fallback.**
   - If the panel cannot be initialised in the timebox, ship the UART/LED demo and move display work to a better-documented device. Record the decision.

**Deliverables:** `drivers/dsi_mtk.S`, `platform/mt6795/panel_s6e3ha0.S` (or generated tables), `drivers/disp.S`, `kernel/fbconsole.S`, `docs/panel.md`.

**Exit criteria:** the phone shows a text console with a blinking cursor; brightness changes; a reboot returns to the console.

**Timebox:** 6 weeks (up to 10 if reversing the panel). Kill/pivot at 10 weeks.

---

### Phase 5 — Input and power (weeks 14–18)

**Goal:** the device is usable without a cable.

Tasks:
1. **I2C driver** (`0x11007000`–`0x11011000`): init, read, write, repeated start, timeouts.
2. **Touch.**
   - Probe likely addresses on I2C0/1/2: GT9xx (`0x5D`/`0x14`), FT5x06 (`0x38`), others.
   - Read chip ID; implement the protocol for the one found.
   - GPIO reset/interrupt from the DWS/board files; EINT 6.
   - Calibrate coordinates to 1440×2560; multitouch if easy.
3. **Keys.**
   - Power/volume via KEYPAD (`0x10010000`) or PMIC/EINT.
   - Long-press power = menu; short press = screen off.
4. **Battery/charging.**
   - PMIC wrapper (`0x1000D000`) and MT6397 registers; AUXADC for battery/charger.
   - Show percentage and charging state; low-battery shutdown.
5. **Power management.**
   - `reboot`/`poweroff` via PSCI `SYSTEM_RESET`/`SYSTEM_OFF` first; PMIC as fallback.
   - Screen off, idle task, CPU frequency scaling later.
6. **PDA shell utilities.**
   - Clock, calendar, notes, calculator, file browser, settings.
   - Persist notes/files in AINA-FS.

**Deliverables:** `drivers/i2c_mtk.S`, `drivers/touch.S`, `drivers/keypad.S`, `drivers/pmic.S`, `user/pda/*`.

**Exit criteria:** touch and keys work; battery status is correct; the device survives a 24-hour soak with screen on/off cycles.

**Timebox:** 4 weeks.

---

### Phase 6 — Userland (weeks 18–24)

**Goal:** a real protected userland with a shell, utilities, and a simple GUI.

Tasks:
1. **EL0 and syscalls.**
   - Per-process page tables, TTBR0 switch, user stacks.
   - `svc` handler, argument validation, copy-from/to-user.
2. **Executables.**
   - Start with the flat `AINA` format; add ELF64 (PT_LOAD, relocations, stack) if time allows.
   - `init` as PID 1: mounts the FS, starts the shell and services.
3. **Library.**
   - Assembly `libaina`: strings, memory, printf, file I/O, framebuffer, input, time.
4. **Shell and utilities.**
   - `ls`, `cat`, `cp`, `mv`, `rm`, `mkdir`, `edit`, `calc`, `clock`, `ps`, `kill`, `mount`, `df`.
5. **GUI toolkit (minimal).**
   - Rectangles, text, buttons, event loop; a launcher and a few apps.
6. **Crash handling.**
   - User faults kill the process, not the kernel; kernel faults panic with a dump.
7. **Tests.**
   - QEMU userland test suite; on-device smoke test.

**Deliverables:** `kernel/exec`, `kernel/syscall`, `user/init`, `user/sh`, `user/apps`, `lib/libaina`.

**Exit criteria:** a userland shell runs at EL0; a fault in a user program does not kill the OS; files persist across reboot.

**Timebox:** 6 weeks.

---

### Phase 7 — Connectivity (weeks 24–32)

**Goal:** USB and WiFi; the phone can exchange data without removing the SD card.

Tasks:
1. **USB device (MUSB, `0x11200000`).**
   - PHY/clock init, endpoint 0 enumeration, CDC-ACM serial, then a fastboot-like bulk protocol.
   - `usb shell` and `usb push/pull`.
2. **Mass storage / MTP.**
   - Expose AINA-FS or a FAT image over USB.
3. **WiFi (MT6630).**
   - SDIO host, WMT/connectivity firmware (`WIFI_RAM_CODE_MT6630`, `WMT.cfg`), 802.11 scan/join, DHCP, TCP/IP.
   - This is a large stack; consider a small lwIP-style TCP/IP port or write a minimal one.
4. **Bluetooth (optional).**
   - UART HCI, pairing, HID keyboard/mouse.

**Deliverables:** `drivers/usb_mtk.S`, `net/`, `drivers/wifi_mt6630.S`.

**Exit criteria:** `usb shell` works; the phone joins a WPA2 network and fetches a URL (or pings).

**Timebox:** 8 weeks. WiFi may slip; USB is the priority.

---

### Phase 8 — Radio, audio, camera (weeks 32–48; research)

**Goal:** evaluate the hard blocks honestly; ship only what is stable.

Tasks:
1. **Modem/CCCI.**
   - Map `AP_CCIF0` (`0x1020A000`), shared memory, mailbox interrupts.
   - Determine whether LK already boots the modem; read `modem_info`.
   - Implement CCCI transport and AT command channel; start with `AT`, `AT+CGMI`, SIM status.
   - Calls/SMS/LTE require the modem's own firmware/OS and a large protocol stack; treat as a multi-month research project.
2. **Audio.**
   - MT6795 audio (`0x11220000`), AK4375 codec on I2C4 (`0x10`), I2S, speaker/headphone.
   - Start with a beep and a WAV player; then voice call audio if the modem works.
3. **Camera.**
   - MIPI CSI, ISP, sensor (24 MP), focus/OIS, flash.
   - This is the least likely v1 feature; document the block and defer.

**Exit criteria:** a written feasibility report with measured progress; at least one of modem/audio works, or a clear decision to drop it.

**Timebox:** 16 weeks, research. Do not let it block v1.0.

---

### Phase 9 — AINA layer and productization (weeks 40+)

**Goal:** make the thesis concrete on the BLU, then prepare the licensable layer.

Tasks:
1. **AINA-1 runtime.**
   - A tiny transformer (1–10 M parameters, int8) in AArch64/NEON assembly.
   - Tokenizer, sampler, KV cache, memory-mapped weights from AINA-FS.
   - Run it as the first scheduled user process (PID 1), owning the framebuffer and input; shell is a child.
   - Measure tokens/s, latency, memory, and power; publish the trace.
2. **Thesis alignment.**
   - The pitch's "3B at 25 tok/s" is a later-silicon claim; the BLU demo proves residency, not performance.
   - Document the gap and the Pixel-class/NPU plan.
3. **Security.**
   - Threat model: unlocked bootloader, physical access, no remote attestation.
   - Reproducible builds, signed release hashes, no telemetry.
   - TrustZone/TEE keys later; do not claim what is not implemented.
4. **Licensing.**
   - Choose a licence (GPL-2.0 for the kernel vs Apache-2.0 for adoption; decide with the business).
   - Write the licensing term-sheet shape from `pitch.md`: per-device royalty, integration engineering, source escrow.
5. **Public artifact.**
   - `docs/bringup/` write-up, photos, boot log, inference trace, video.
   - A 5-minute demo and a 2-minute cut, per `pitch.md`.

**Exit criteria:** a video of the BLU booting AINAOS, running a tiny model as the first process, with a reproducible build and a public write-up.

**Timebox:** 8–12 weeks after v1.0.

---

## 5. Week 1 checklist (do this first)

### 5.1 Backups

- [ ] `adb devices` sees the phone; enable USB debugging if needed.
- [ ] `adb shell dd if=/dev/block/mmcblk0p2 of=/sdcard/nvram.img` + `adb pull`; SHA-256; two copies.
- [ ] Dump `boot`, `recovery`, `lk`, `seccfg`, `proinfo`, `protect1/2`, `secro`, `tee1/2`, `logo`, `para`, `frp`, `expdb`.
- [ ] Compute eMMC size: `adb shell cat /sys/block/mmcblk0/size` (512-byte sectors).
- [ ] Full dump with mtkclient (`python mtk.py rf flash.bin`) if disk space allows; otherwise schedule it.
- [ ] Verify a restore: flash stock `boot.img`, boot Android, confirm IMEI/NVRAM.

### 5.2 Capture stock truth

```bash
adb shell cat /proc/cmdline
adb shell cat /proc/meminfo
adb shell cat /proc/partitions
adb shell cat /proc/interrupts
adb shell getprop > getprop.txt
adb shell dmesg > dmesg.txt
adb shell ls -l /dev/block/platform/mtk-msdc.0/by-name
adb shell cat /sys/class/graphics/fb0/virtual_size
adb shell cat /sys/class/graphics/fb0/stride
adb shell cat /sys/class/backlight/*/max_brightness
adb shell ls /sys/bus/i2c/devices
adb shell cat /sys/bus/i2c/devices/*/name
adb shell cat /proc/bus/input/devices
adb shell getevent -l    # touch the screen, then Ctrl-C
adb shell dmesg | grep -i -E 'lcm|panel|touch|goodix|ft5|ccci|md1|memory|dram|psci'
```

Root-only extras (if available): `/sys/kernel/debug/gpio`, `/sys/kernel/debug/pinctrl/*/pinmux-pins`, `/sys/kernel/debug/clk/clk_summary`, `/sys/kernel/ccci/modem_info`.

### 5.3 Extract the boot chain

From `STUFF/ROMS/Gionee_E8_0301_T5391.zip`:
- `Firmware/lk.bin` (271,128 bytes)
- `Firmware/MT6795_Android_scatter.txt` (8,046 bytes, correct layout)
- `Firmware/preloader_gionee6795_lwt_l1.bin`
- `Firmware/boot.img`, `recovery.img`, `logo.bin`, `secro.img`

Copy to `reference/firmware/` (gitignored) and hash them. The correct scatter is already written to `device/blu-pure-xl/scatter.txt`; the old one is renamed `WRONG-DO-NOT-USE`.

### 5.4 Toolchain

```bash
wsl -d Ubuntu-22.04
sudo apt update
sudo apt install -y build-essential gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu \
  qemu-system-arm device-tree-compiler android-sdk-libsparse-utils abootimg python3-pip
aarch64-linux-gnu-gcc --version
qemu-system-aarch64 --version
```

### 5.5 First payload

- [ ] `boot/start.S`, `boot/linker.ld`, `tools/mkbootimg.py`.
- [ ] Print `AINAOS v0.1` on UART3; fall back to UART0.
- [ ] Heartbeat every second.
- [ ] `brk #0` panic test.
- [ ] Build, hash, and record.

### 5.6 First flash

- [ ] Try `adb reboot bootloader` → `fastboot devices`.
- [ ] If fastboot: `fastboot flash boot boot.img`; `fastboot reboot`.
- [ ] If not: `python mtk.py w boot boot.img`; `python mtk.py reset`.
- [ ] If not: SP Flash Tool, correct scatter, **only `boot` checked**, preloader unchecked.
- [ ] Observe UART3/UART0, then LK framebuffer, then LED.
- [ ] Restore stock `boot.img`; confirm Android boots.

---

## 6. Repository layout

Proposed new layout. Keep the old Linux work as reference; do not delete it.

```
AINAOS/
  PLAN.md                  <- this file
  README.md                <- direction banner + device facts
  general.md               <- safety bible (correct the readback length)
  pitch.md                 <- thesis
  LICENSE                  <- decide later
  boot/
    start.S                <- entry, EL detection, stack, BSS
    vectors.S              <- exception vectors
    linker.ld              <- link at 0x40080000
    stage1/                <- UART, eMMC, GPT, stage-2 loader
  kernel/
    kmain.S
    mm/                    <- MMU, page allocator
    irq/                   <- GIC, timer
    sched/                 <- tasks, context switch
    syscall/               <- svc ABI
    panic.S
    lib/                   <- mem/string/printf/crc
  drivers/
    uart_mtk.S
    gic.S
    timer.S
    mmc_mtk.S
    i2c_mtk.S
    touch.S
    keypad.S
    pmic.S
    disp.S
    dsi_mtk.S
    usb_mtk.S
  fs/
    ainafs/                <- superblock, inodes, dirs
    archive/               <- tar/ustar reader
  user/
    init/
    sh/
    apps/
  platform/
    mt6795/                <- memory map, clocks, pinmux, panel tables
    qemu-virt/             <- test HAL
  device/blu-pure-xl/
    partitions.txt
    scatter.txt            <- correct one
    panel-s6e3ha0.md
    gpio.md
  tools/
    mkbootimg.py
    stage2.py
    expdb_decode.py
    crc32.py
    font.py
    backup.sh
    restore.sh
  tests/
    qemu/
    unit/
  docs/
    bringup-log.md
    hardware/
    decisions/
    reproduce.md
  reference/               <- gitignored blobs, old Linux tree, ROM extracts
```

Repo hygiene:
- `reference/` and all firmware blobs are gitignored.
- `STUFF/` stays untracked.
- `STUFF/vivo2027_specs.md` (IMEIs) never enters git.
- Add a `docs/reference/README.md` explaining what is local-only and why.
- If blobs must be shared, use Git LFS with a clear "no licence granted" note; prefer hashes + extraction scripts.

---

## 7. Build, flash, and debug workflows

### 7.1 QEMU loop (fastest, no hardware)

```bash
make qemu
# or
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 1G -nographic \
  -kernel build/ainaos-qemu.elf
```

Use it for MMU, exceptions, scheduler, shell, filesystem, userland, and CI. It cannot test MT6795 drivers, but it catches most logic bugs.

### 7.2 Fastboot loop (preferred on hardware)

```bash
fastboot devices
fastboot flash boot build/boot.img
fastboot reboot
# stage 2 only:
fastboot flash cache build/stage2.img
fastboot reboot
```

Test whether LK's fastboot accepts unsigned images. If it refuses, use mtkclient or SPFT.

### 7.3 Stage1/stage2 loop

- Stage 1 in `boot`: UART, eMMC, GPT, load stage 2 from `cache` offset 0, CRC check, jump.
- Stage 2: the OS.
- Iterate with `fastboot flash cache` (or `adb push` + `dd` in TWRP) and reboot.
- Keep a "safe" stage 2 in `boot` so a bad cache image cannot brick the boot path; stage 1 falls back to the embedded image.

### 7.4 SP Flash Tool / mtkclient loop

- SPFT: correct scatter, "Download Only", only the target partition checked, preloader **never**.
- mtkclient: `python mtk.py w boot boot.img`, `python mtk.py reset`; `rf` for full dumps; `printgpt` to verify.
- Keep the stock images and a known-good `boot.emmc.win` in two places.

### 7.5 Log decoding

- UART: capture with a USB-UART adapter at 921600 8N1; log to a file with timestamps.
- Framebuffer: screenshot via camera or a debug photo; later a `fb_dump` command over UART.
- expdb: `tools/expdb_decode.py` reads the magic header, length, CRC, and prints lines.
- Panic: include a short code (e.g., `P01` = data abort, `P02` = prefetch abort, `P03` = undefined instruction) that can be blinked on the LED.

---

## 8. Testing and quality gates

| Gate | Check | When |
|---|---|---|
| Build | `make` succeeds with `-Werror` for assembler warnings | Every commit |
| Size | stage 1 ≤ 1 MB; full OS ≤ 8 MB (initial) | Every commit |
| No C | no `.c` under kernel/drivers/boot/fs/user | Every commit |
| No blobs | no `.bin`/`.img`/`.so` in git | Every commit |
| QEMU | boots to `AINAOS>` within 5 s | CI |
| Unit | CRC32, GPT parser, AINA-FS, string/mem routines | CI |
| Hardware smoke | boot, shell, `part list`, `fb test`, `touch test` | Each phase |
| Soak | 24 h with screen/touch/timer activity | Before v0.5 |
| Restore | stock boot + Android boots | Every risky change |
| Reproducible | two builds from the same commit hash match | Before release |

---

## 9. Risk register

| Risk | Likelihood | Impact | Mitigation | Trigger/pivot |
|---|---|---|---|---|
| LK rejects unsigned `boot.img` | Medium | High | Test early; `seccfg unlock`; patched LK; `fastboot boot`; mtkclient | If rejected after 1 week, patch LK or use a supported device |
| No accessible UART | Medium | High | LK framebuffer, LED blink, expdb, USB | If no channel after 2 weeks, pivot to framebuffer/LED |
| Panel driver unavailable | High | High | Reuse LK framebuffer; find source; reverse binary; logic analyser | If no display after 10 weeks, ship headless and move on |
| Wrong scatter / brick | Low if disciplined | Critical | Correct scatter, preloader untouched, full backup, TWRP | Restore stock; if preloader damaged, BROM/DA recovery |
| eMMC driver unstable | Medium | Medium | PIO read-only first; single-block; timeouts; fallback to boot-image stage 2 | If unstable after 4 weeks, keep stage 2 in boot |
| Modem/CCCI too large | High | Medium | Defer; document; no calls in v1 | Drop cellular from v1 |
| Camera too large | High | Low | Defer; document | Drop from v1 |
| Thermal/power issues | Medium | Medium | Idle task, screen off, frequency scaling later; measure | Throttle; reduce scope |
| Time overrun | High | High | Phase timeboxes, kill criteria, weekly log | Cut features, not safety |
| Blob/licence problem | Medium | Medium | No blobs in git; manifest + hashes; legal review | Replace or drop the feature |
| Solo-founder bandwidth | High | High | Ruthless scope; QEMU/CI; document; hire/contract later | Extend timeline or narrow v1 |

---

## 10. Scope cuts and kill criteria

**Ship v1.0 without:** cellular, camera, WiFi if it slips, Bluetooth, sensors beyond touch, suspend-to-RAM, GPU, Android apps.

**Kill/pivot criteria:**
- No boot log after 2 weeks of Phase 1 → change debug channel or boot entry; after 4 weeks, pivot to a better-documented device.
- No display after 10 weeks of Phase 4 → ship headless, move display to a supported device.
- No stable eMMC after 4 weeks → keep stage 2 in the boot image and continue with the shell.
- No modem progress after 8 weeks of Phase 8 → drop cellular from v1.
- If the whole bare-metal path stalls for 6 months, pivot to a Pixel-class device with UART/fastboot and a known panel; the thesis does not depend on the BLU.

The BLU is the cheap proof, not the product. `pitch.md` already says this; keep it true.

---

## 11. Open questions to answer on hardware

1. Does LK accept an unsigned `boot.img`? Which key combo enters fastboot?
2. Which UART is physically accessible, and where are the test pads? UART3 or UART0?
3. What is the actual DRAM size and top? Why does the DTB say 488 MB?
4. Where does LK place the modem/CCCI reservation? Which addresses must we avoid?
5. What is LK's `fb_base`, `vram`, pixel format, and does the panel stay on after the jump?
6. Which touch controller is fitted (GT9xx, FT5x06, other), at which I2C address and GPIOs?
7. What is the exact S6E3HA0 init sequence, and where can we obtain the driver source?
8. Is `seccfg` locked? Does `mtkclient da seccfg unlock` work?
9. Does PSCI `CPU_ON` work from our payload? If not, does `mt-boot` at `0x40000200` work?
10. What is the exact eMMC size and partition table on this unit (64 GB vs 32 GB variants)?
11. Are there hardware differences between the BLU Pure XL, Gionee E8 and Allview X2 Xtreme (RAM, panel, touch, camera)?
12. Does the phone have a spare/test-point JTAG or UART header?
13. What is the legal status of the stock blobs, and what can be redistributed?
14. Which licence should the OS use (GPL vs permissive) given the licensing thesis?
15. What is the minimum useful v1.0 feature set for the demo (clock/notes/calculator/files, or just shell+display)?

---

## 12. Appendices

### A. Stock boot image header (verified)

```
magic        ANDROID!
kernel_size  0x00629DA1
kernel_addr  0x40080000
ramdisk_size 0x0000D9001
ramdisk_addr 0x44000000
second_size  0
second_addr  0x40F00000
tags_addr    0x4E000000
page_size    2048
dt_size      0
name         1442413460
cmdline      bootopt=64S3,32N2,64N2
```

Kernel: gzip, decompresses to 14,860,324 bytes; Linux 3.10.72+; appended DTB at `0x623888`, size 27,929 bytes.

### B. Partition table (device truth)

See §2.4. Critical safety points:
- `nvram` = `mmcblk0p2` = IMEI; back up first.
- `boot` = `mmcblk0p7`; `recovery` = `mmcblk0p8`; `lk` = `mmcblk0p6`.
- `cache` = `mmcblk0p17`; `userdata` = `mmcblk0p18`; `expdb` = `mmcblk0p13`.
- The repo's old scatter is wrong; use the Gionee/BLU scatter or the device GPT.

### C. MMIO map

See §2.5. Add new addresses only with a source (DTB node, kernel source file, LK string, or measured experiment).

### D. Useful commands

**Backup**
```bash
adb shell dd if=/dev/block/mmcblk0p2 of=/sdcard/nvram.img
adb pull /sdcard/nvram.img
python mtk.py r boot boot.img
python mtk.py rf flash.bin
python mtk.py printgpt
```

**Flash**
```bash
fastboot flash boot boot.img
fastboot flash cache stage2.img
python mtk.py w boot boot.img
python mtk.py reset
```

**Build**
```bash
make
make qemu
make bootimg
make stage2
make log
```

**Decode**
```bash
dtc -I dtb -O dts stock_dtb.dtb
aarch64-linux-gnu-objdump -D -b binary -m aarch64 lk.bin
strings -a lk.bin | grep -i -E 'lcm|fb_base|fastboot|cmdline'
```

### E. References in this repo

- `README.md` — device specs and original constraints.
- `general.md` — golden rule, NVRAM, readback, TWRP (correct the length).
- `pitch.md` — thesis, milestones, kill criteria, business model.
- `AINAOS - ChatGPT/stock-config-20261104-010742/partitions.txt` — partition truth.
- `AINAOS - ChatGPT/stock-config-20261104-010742/ueventd-files.txt` — device nodes.
- `blu-xl/docs/reference/stock_boot.dts` — decompiled stock DTB.
- `blu-xl/docs/reference/lk_missing.txt` — rewritten with the `lk.bin` findings (panel `gn_smd_s6e3ha0_wqhd`).
- `STUFF/ROMS/Gionee_E8_0301_T5391.zip` — `lk.bin`, correct scatter, preloader, boot/recovery.
- `STUFF/MTK SOURCE CODE/MT6795.kernel-master.zip` — 3.10 kernel reference (different board).
- `STUFF/mtkclient_README-USAGE.md...html` — mtkclient commands.
- `STUFF/rabbit_r1_boot_notes...html` — MTK boot-chain mental model.

External references to consult:
- Linux arm64 boot protocol (`Documentation/arm64/booting.rst`).
- ARM GIC-400 architecture and MTK `mt-gic` driver.
- MTK `mt65xx_lcm_list.c`, `ddp_dsi.c`, `mtkfb.c`, `mt_msdc.c`, `mtk_uart.c`, `pwrap.c`.
- PSCI specification (SMC calling convention).
- Android boot image format (`mkbootimg`).
- GPT specification.

### F. Glossary

| Term | Meaning |
|---|---|
| BROM | Boot ROM in the SoC; first-stage, AArch32 |
| DA | Download Agent used by SP Flash Tool / mtkclient |
| LK | Little Kernel; MTK's bootloader |
| ATF/TF-A | ARM Trusted Firmware (EL3) |
| PSCI | Power State Coordination Interface (SMC) |
| CCCI | MTK modem/host communication interface |
| DSI | MIPI Display Serial Interface |
| OVL/RDMA | MTK display overlay / read DMA blocks |
| PMIC | Power management IC (MT6397) |
| GPT | GUID Partition Table |
| EL0/1/2/3 | AArch64 exception levels |
| PPI/SPI | Private/Shared Peripheral Interrupt |
| TE | Tearing effect signal from a command-mode panel |
| AINA-FS | The planned AINAOS filesystem |
| AINA-1 | The tiny on-device model demo |

---

## 13. Decision log

| ID | Decision | Rationale |
|---|---|---|
| D1 | Bare-metal, no Linux kernel | The thesis is control of the base layer; Linux would be a scaffold, not the product |
| D2 | Assembly-only runtime; Python tooling | Matches the repo's new purpose; keeps the kernel small and auditable |
| D3 | Keep stock preloader and LK; replace only `boot` | Lowest brick risk; reuses DRAM/eMMC/panel/modem init |
| D4 | Stage 1 in `boot`, stage 2 in `cache` | Fast iteration without reflashing `boot` |
| D5 | QEMU-virt HAL for CI | Test the portable core without hardware |
| D6 | AINA-FS + flat binary first, ELF later | Simpler in assembly; enough for v1 |
| D7 | Freeze `blu-xl/` as reference | Preserve the Linux work without letting it define the project |
| D8 | No blobs or IMEIs in git | Legal and privacy safety |
| D9 | Defer cellular/camera/fingerprint/WiFi until after Demo MVP | Prioritise boot + background LLM + Slab-Metro GUI Harness first for funding demo; tackle full hardware post-demo via `morluto/rea` (`#119`) and Halium-wrapping research (`#115`) |
| D10 | BLU demo proves residency, not LLM performance | Honest alignment with `pitch.md` and the hardware |
| D11 | Slab-Metro GUI (`docs/gui-spec.md`, `#117`) | Windows Phone Metro × Lumen OS 2 visual language + AINA Harness capability registry |

---

*End of plan. Update `docs/bringup-log.md` after every hardware attempt; a plan that is not updated against reality becomes fiction.*
