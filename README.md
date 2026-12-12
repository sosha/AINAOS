# AINAOS

> **Direction change (2026-11-28).** The goal is no longer a Halium / postmarketOS /
> Lineage port. AINAOS is now **a small OS written in AArch64 assembly that boots
> and runs on the phone**. The old Linux work in `blu-xl/` is frozen reference.
> Read **`PLAN.md`** for the step-by-step plan, verified addresses, and safety rules.
>
> What changes in practice: we keep the stock boot chain (BROM → preloader → LK),
> replace only the `boot` partition payload, and build the kernel, drivers,
> filesystem, shell and userland in assembly. No Linux kernel, no C in the runtime.

Target device: **BLU Pure XL** (MediaTek MT6795 Helio X10), a 2015 flagship that
Android abandoned. It is the tuition device: cheap, fully documented here, and
hard enough to be honest.

## Target Device: BLU Pure XL (2015)

| Item | Spec |
|---|---|
| Codename / Model | BLU Pure XL (P0030WW) / Gionee Elife E8 / Allview X2 Xtreme |
| Release | September 2015, discontinued, $349 unlocked |
| SoC | MediaTek MT6795 Helio X10 |
| CPU | Octa-core 2.0 GHz Cortex-A53 (AArch64) |
| GPU | PowerVR G6200 |
| RAM | 3 GB nominal — **verified on device 2026-11-30**: System RAM `0x40000000–0xEBFFFFFF`, `MemTotal` 2,775,776 kB (2.65 GiB usable). The 2 GB claim is wrong; see `PLAN.md` §1.2 and §3.5 |
| Memory | 64 GB (32 GB variants exist) — this unit: 122,142,720 sectors = 62,537,072,640 B (~58.2 GiB) |
| Camera | 24 MP, 5632 x 4224, OIS, PDAF, dual-LED flash |
| Secondary Camera | 8 MP |
| Sensors | Accelerometer, gyro, proximity, compass |
| Connectivity | Wi-Fi 802.11 a/b/g/n, hotspot, Bluetooth 4.0 |
| Battery | 3500 mAh |
| Dimensions | 164 x 82.2 x 9.3 mm |
| Weight | 207 g |
| Display | AMOLED, 6.0 in, 1440 x 2560 (~490 ppi), **Samsung S6E3HA0, DSI command mode** |
| Touch | Unknown controller — identify on device (`PLAN.md` §11) |
| Stock OS | Android 5.1, kernel 3.10.72, build 2015-09-16 |
| Boot chain | BROM → preloader (eMMC boot0) → LK → `boot` |

Sources: GSMArena, PhoneArena, MediaTek/BLU press (Sep 2015), plus the stock
firmware itself (`boot.img`, `lk.bin`, DTB). Where the marketing spec and the
firmware disagree, the firmware wins and the discrepancy is recorded.

## Goal

Build a bootable, understandable OS in AArch64 assembly that boots on the
BLU Pure XL, runs an **on-device LLM daemon in the background**, and loads a
**Slab-Metro GUI + Action Harness** (Windows Phone Metro ×
[Lumen OS 2](https://github.com/dosty340-max/lumen-os-2); see
[`docs/gui-spec.md`](docs/gui-spec.md)) capable of driving phone functions from
user input.

### Immediate Priority — Funding Demo MVP (ASAP)
1. **Boot on BLU Pure XL silicon** (`boot` payload, UART0/LK framebuffer output, verified restore).
2. **Background LLM daemon** running in EL0 (NEON-enabled, large RAM slab, IPC channel).
3. **Slab-Metro GUI + Action Harness** loaded on the device display, sending user prompts to the background LLM and executing OS/device actions (with full hardware drivers wired cleanly behind the capability registry post-demo).

### Phased Roadmap
1. **v0.1** — payload boots from `boot` and proves itself on a real hardware channel (UART, LK framebuffer, or LED).
2. **v0.2** — MMU, exceptions, GIC, timer, scheduler, UART shell (QEMU core green; MT6795 GIC/UART fixes queued).
3. **Demo MVP** — LK framebuffer (`fb_info`/`fb_flush`), NEON/large-slab EL0, background LLM daemon + Slab-Metro GUI & Harness.
4. **v0.3** — eMMC + GPT + stage-2 loading from `cache` (fast dev loop).
5. **Post-Demo Full Phone Hardware** — touch, keys, battery, Camera (24 MP/8 MP), Fingerprint (`fpc1020`), WiFi/BT (`MT6630`), Audio (`AK4375`), Sensors, and Phone/Modem (`CCCI`), enabled via [`morluto/rea`](https://github.com/morluto/rea/) reverse engineering and/or Halium-style driver wrapping research.

> **Note:** Full phone capabilities (cellular/modem, 24 MP camera, fingerprint, WiFi) are **post-demo targets** rather than permanent exclusions. Current kernel/ABI work (`mmu.S`, `syscall.S`, `sched.S`) must keep the path open for NEON, >2 MB slabs, framebuffer/input syscalls, IPC, and device-capability routing. See `PLAN.md` §3.2 and §10.

## Safety first

Read `general.md` before touching the phone. The short version:

- **NEVER flash `preloader`.** It lives in eMMC boot0 and is the only true brick
  risk. The correct scatter has `preloader is_download: false`.
- **Back up `nvram` (`mmcblk0p2`)** — it holds IMEI and radio calibration.
- **Use `device/blu-pure-xl/scatter.txt`**, not the old file in `blu-xl/stock/`.
  The old one has the wrong `boot`/`system` offsets and omits `lk` and `nvram`.
- Keep stock `boot.img`, `recovery.img`, `lk.bin`, and a full dump, in two places.
- Verify restore before every risky change.

## Repository layout

```
AINAOS/
  PLAN.md              — the plan of action (read this)
  README.md            — this file
  general.md           — unbrick rules, backups
  pitch.md             — why AINAOS exists
  boot/                — entry, vectors, linker script, stage 1   (start.S)
  kernel/              — mm, irq, sched, syscall, panic, lib      (skeleton)
  drivers/             — uart, gic, timer, mmc, i2c, disp, usb     (skeleton)
  fs/                  — AINA-FS, archive reader                  (skeleton)
  user/                — init, shell, apps                        (skeleton)
  platform/            — mt6795 (real) and qemu-virt (test)        (skeleton)
  device/blu-pure-xl/  — correct scatter, partitions, panel notes
  tools/               — build gates, mkbootimg, stage2, backup    (partial)
  tests/               — toolchain smoke test, QEMU and unit tests
  docs/                — bringup log, hardware truth, build docs, research notes (docs/research/)
  reference/           — gitignored blobs and old Linux tree       (local)
  blu-xl/              — FROZEN reference: abandoned Linux port (submodule)
  STUFF/               — local toolkit and ROMs (untracked)
```

## Getting the code

`blu-xl/` is a git submodule: the frozen Linux port, kept as hardware reference.
Clone recursively so it is present:

```bash
git clone --recurse-submodules https://github.com/sosha/AINAOS.git
```

If you already cloned without it:

```bash
git submodule update --init
```

The AINAOS build does not depend on `blu-xl/`. It is documentation only.

## Build

```bash
make          # gates, then build the payload if sources exist
make test     # gates + toolchain smoke test + tests/unit
make size     # enforce the size budgets
```

The runtime is AArch64 assembly only; Python is tooling. See `docs/build.md`
for targets, budgets, and the no-C/no-blob gates.

## Quick start (safe)

1. Read `PLAN.md` §5 (week-1 checklist) and `general.md`.
2. Back up `nvram` and the critical partitions. Verify the hashes.
3. Confirm the eMMC size and the real partition table; do not trust the old
   readback length.
4. Install the toolchain in WSL Ubuntu 22.04 (see `PLAN.md` §5.4).
5. Build the v0.1 payload, flash **only `boot`**, observe the log.
6. Restore stock `boot.img`; confirm Android still boots.

## Roadmap

- [x] Device research, stock firmware parsing, boot-image contract verified
- [x] Correct partition table and scatter
- [x] Panel and console identified from `lk.bin`
- [x] Plan of action (`PLAN.md`) and Slab-Metro GUI + Harness spec (`docs/gui-spec.md`)
- [ ] Phase 0: backups, ground-truth capture, toolchain
- [ ] **Demo Critical Path (ASAP):**
  - [ ] Fix MT6795 GIC/UART blockers (`#80`, `#111`), first flash & LK framebuffer (`#16`, `#17`, `#38`)
  - [ ] Kernel LLM/GUI prerequisites: FP/NEON, >2 MB slabs, FB/Input/IPC syscalls, TCB reaping (`#112`, `#118`)
  - [ ] Background LLM daemon (`#67`, `#68`, `#69`)
  - [ ] Slab-Metro GUI + Action Harness (`#56`, `#117`)
- [ ] Phase 3+: eMMC + GPT + stage-2 fast loop (`#29`, `#103`, `#104`, `#105`)
- [ ] Post-Demo Full Phone Hardware: Touch, keys, battery, Camera, Fingerprint (`fpc1020`), WiFi/BT, Modem/Phone, Audio (`#115`, `#116`, `#119`)

## Contributing

PRs welcome. No `preloader.bin`, no NVRAM/IMEI dumps, no proprietary blobs in
git. The runtime is assembly; Python is fine for tooling and tests. One hardware
block per change, and every MMIO address needs a documented source.

## Known-wrong facts in the old tree

The frozen `blu-xl/` tree contains useful research but several errors that could
cost a device. They are listed in `PLAN.md` §1.2 and `blu-xl/AGENTS.md`. In short:
wrong scatter, wrong panel guess, wrong TWRP image, wrong readback length, and a
RAM size that disagrees with the spec: `blu-xl/README.md` says 2 GB, but the
device reports 2,775,776 kB of usable RAM across `0x40000000–0xEBFFFFFF`, i.e.
the 3 GB variant. The corrected versions live in `device/blu-pure-xl/`,
`PLAN.md` and `docs/hardware/device-backup-manifest.txt`.

## Environment notes

- **GitHub CLI / `gh` and credential helpers are Windows-only in this setup.** The
  WSL Ubuntu 22.04 shell has no GitHub token or SSH key, and
  `credential.helper=libsecret` is broken there (`git: 'credential-libsecret'
  is not a git command`). Do all `git push` / `gh` work from Windows
  (`git -C D:\Documents\AINAOS ...`), never from WSL.
- **Platform tools** (adb/fastboot) live at
  `C:\Program Files\platform-tools\` on Windows (also mirrored under
  `STUFF/TOOLS/platform-tools-latest-windows/platform-tools/`). The device
  serial is `FAQCJZGYSGQW6HEA`.
