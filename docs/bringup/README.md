# Bring-up pack (#73)

Everything a stranger needs to reproduce the AINAOS bring-up: build it,
run it in QEMU, flash it to a BLU Pure XL, and know what evidence to
expect. Device photos and the demo video are the only pieces still
pending a hardware session (checklist at the bottom).

## Contents

| Document | What |
|---|---|
| `../bringup-log.md` | Chronological hardware log (one entry per attempt, image hash + observed result) |
| `../build.md` | Make targets, size budgets, gates |
| `../toolchain.md` | Pinned toolchain versions + install commands |
| `../flash-checklist.md` | Pre-flash checks for the MT6795 boot path |
| `../restore.md` | Returning the phone to stock Android |
| `../hardware/device-backup-manifest.txt` | Stock partition hashes/offsets (verify before and after every flash) |
| `../../PLAN.md` | Master plan; `../../pitch.md` the pitch |

## Reproduce the build

```bash
# Pinned environment: see ../toolchain.md (Ubuntu 22.04 + aarch64 cross gcc)
git clone https://github.com/sosha/AINAOS.git && cd AINAOS
make check                                   # no-C / no-blob gates
make test                                    # QEMU unit suite (PLATFORM=qemu)
make PLATFORM=mt6795 test                    # same suite, MT6795 objects
make PLATFORM=mt6795 bootimg                 # build/boot.img for the phone
make PLATFORM=qemu kernshell                 # QEMU shell image
```

QEMU smoke run (banner + prompt; kill with Ctrl-A x):

```bash
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M -nographic -nic none \
    -kernel build/ainaos.qemu.kshell.elf
```

Reference hashes at HEAD `0eec988` (2026-12-12, reproducible builds —
rebuilding from the same tree reproduces these byte-for-byte):

| Artifact | Bytes | SHA-256 |
|---|---|---|
| `build/boot.img` (MT6795) | 57,344 | `d9ebfbc434ad29fbff6b44ea71d6a2c8534fa60d2be92be88fe2f5e5b1e463f6` |
| `build/logo-ainaos-charge.img` | 8,388,608 | `6ad551e8b81031d7db0a499327732a8f010aaf793f7179f496db1c599faa99d3` |
| stock `boot.img` (restore) | 16,777,216 | `cf2b71c189bdff37da6a46dc9f115481b950142946069fe3f292627e8b2e47e4` |
| stock `logo.img` (restore) | 8,388,608 | `dbef688215262b8448376b75e92bff59d62f5a22712cb4f96b5a9d1401d9e03f` |

Splashes/logo tooling needs the Gucina fonts plus Welcome Darling and
Lucida Handwriting (`tools/make_logo.py` header lists search paths and
env overrides); `tests/unit/test_logo120.sh` skips its charge-build
checks explicitly when they are absent.

## Flashing the phone (summary — see ../flash-checklist.md)

Hard rules: **never write the preloader** (`boot0`); verify readback
hash after every `dd` (verify only the first `image_size` bytes for
`boot.img`, the full partition for `logo`); the device `dd` silently
skips writes given unsupported flags — always read back.

```bash
# In TWRP over adb (by-name paths; confirm with ls first):
adb push build/boot.img /tmp/boot.img
adb shell "dd if=/tmp/boot.img of=/dev/block/platform/mtk-msdc.0/by-name/boot bs=57344 count=1"
adb shell "dd if=/dev/block/platform/mtk-msdc.0/by-name/boot bs=57344 count=1 | sha256sum"
# must print d9ebfbc4... above. Logo likewise with bs=8388608 count=1 (full hash).
```

Restore stock Android the same way with `backups/stock-20261130/boot.img`
(sha `cf2b71c1…`, full-partition hash), then confirm
`adb shell getprop sys.boot_completed` → `1`. The AINAOS charge logo on
`logo` (p11) is kept by owner decision; stock logo
(`dbef6882…`) is in the same backup set if ever wanted back.

## Evidence log (selected)

Full chronology in `../bringup-log.md`. Highlights:

- **2026-11-30** — Rooted stock backup: all 16 GPT partitions hashed,
  NVRAM duplicated; boot chain untouched
  (`../hardware/device-backup-manifest.txt`).
- **2026-12-10/11** — First hardware boots: `mmc_init` rc=0 (OCR
  `0xC0FF8000`, hclk 200 MHz) after CNTPCT_EL0-freeze PMU fallback +
  divider fix; stage-2 CRC jump to `0x46200000` and corrupt-image
  fallback both verified on device; charge UI verified (#120/#122);
  stock restored after each session.
- **2026-12-11** — Touch presence confirmed on hardware (DSX/RMI4 at
  I2C2 `0x20`, kernel `synaptics_dsx_i2c`, F12 reporting).
- **2026-12-12** — Host-side: PDT dump hang root-caused/fixed
  (`5ef8f4a`), splash v4 (`32bc7e2`), clock/TOPRGU/stage2full packed
  (#48/#49/#105), EL0 framebuffer draw proven (`0eec988`). QEMU suites
  targeted re-runs all PASS (see git log).

## Pending capture checklist (next device session, #137)

- [ ] Boot splash v4 frame (LK display is brief — photograph at power-on)
- [ ] PDT dump lines (`DSX PDT:`, `Fxx d.. q..`, `PDTend n=..`,
      `F01Q/F11Q/F12Q`) from Diagnostics → Console fullscreen at boot
- [ ] HOME + Diagnostics screens at 1440×2560 (#125 pixels)
- [ ] Off-mode charging wave/digits with the v4 charge logo
- [ ] 5-minute demo video (boot → shell → display → LLM demo) + 2-minute cut

Issues: #73 (this pack), #137 (device verification), #45 (touch),
#125 (GUI), #58/#106 (USB/fastboot, blocked on hardware register map).
