# S6E3HA0 panel init — research notes (#39)

Status: **partial**. The panel identity, framebuffer geometry and the
DISPSYS/MIPI register map are established from stock artifacts (below).
The DSI init-command sequence itself is **not yet extracted**: it lives
in the stock kernel's LCM driver table, and neither the `blu-xl`
submodule nor public code indexes contain the MTK `gn_smd_s6e3ha0_wqhd`
driver source (searches 2026-12-12, see "Upstream search"). This note
records exactly what is verified, what was tried, and the next steps.
Do not program the panel from mainline data until the sequence is
recovered — a wrong init can hang the DSI host or stress the panel.

## Verified from stock artifacts

### Panel identity

- `/proc/cmdline` (stock runtime dump, `docs/hardware/stock-runtime/cmdline.txt`):
  `lcm=1-gn_smd_s6e3ha0_wqhd` — Samsung S6E3HA0, WQHD 1440×2560.
- Stock kernel Image contains the same string exactly once
  (`gn_smd_s6e3ha0_wqhd` at Image file offset `0xb9b1b8` in the
  decompressed Image from `reference/firmware/boot.img`).

### Framebuffer geometry (stock mtkfb)

From `docs/hardware/stock-runtime/fb.txt`:

```
name=mtkfb
virtual_size=1440,10240
stride=5760
bits_per_pixel=32
modes=U:1440x2560p-0
```

### DTB register map (extracted from stock boot.img)

Stock `boot.img` (unpatched, `reference/firmware/boot.img`,
sha256 `237b7273…` per `device-backup-manifest.txt`) carries a gzip
kernel (decompresses to 14,860,324-byte Image) plus an appended DTB
(27,929 bytes at kernel-blob offset 6438161). Decompiled with `dtc`
1.6.1; display-relevant nodes:

| Block | Base | Size | Notes |
|---|---|---|---|
| DISPSYS | 0x14000000 | 0x1000 + siblings | aggregate node below |
| DISP_OVL0 | 0x1400C000 | 0x1000 | |
| DISP_OVL1 | 0x1400D000 | 0x1000 | |
| DISP_RDMA0/1/2 | 0x1400E000/0x1400F000/0x14010000 | 0x1000 | |
| DISP_WDMA0/1 | 0x14011000/0x14012000 | 0x1000 | |
| DISP_COLOR0/1 | 0x14013000/0x14014000 | 0x1000 | |
| DISP_AAL | 0x14015000 | 0x1000 | |
| DISP_GAMMA | 0x14016000 | 0x1000 | |
| DISP_MERGE | 0x14017000 | 0x1000 | (+ further 0x14018000–0x14021000 siblings in the aggregate `reg` list) |
| MIPI_TX0 | 0x10215000 | 0x1000 | DSI TX |
| MIPI_TX1 | 0x10216000 | 0x1000 | |
| MIPI_RX_ANA_CSI0/1/2 | 0x10217000/8/9 | 0x1000 | camera RX, not display |
| DSI_TE_1 eint | — | — | TE interrupt node `mediatek, DSI_TE_1-eint` |

The aggregate `DISPSYS@0x10002000` node lists all of the above in one
`reg` array (including `0x10215000/0x10216000`) with a long IRQ list
(SPI numbers in the 0x8a–0xcc range as stored). Full decompile is
reproducible: split the boot.img kernel blob at the `d00dfeed` magic,
trim to 27,929 bytes, `dtc -I dtb -O dts`.

Note the DTB contains **no panel init commands** — on MTK platforms the
LCM init sequence is a table in the kernel's LCM driver, selected by
the `lcm=` cmdline string above.

## Upstream search (negative results, 2026-12-12)

- `blu-xl` submodule: defconfig + device makefiles + firmware blobs
  only — no kernel source, no DTB, no panel driver.
- `vufa/android_kernel_mt6795` (MT6795 vendor kernel):
  `drivers/misc/mediatek/lcm/` carries Truly panels only
  (`nt35598_wqhd…`, `r63319/r63419/r63423_wqhd…`) — no Samsung panel.
- Sourcegraph (fork/archived included) and GitHub code search:
  no indexed hits for `gn_smd_s6e3ha0_wqhd` / `lcm_s6e3ha0` /
  `s6e3ha0_wqhd` in MTK trees.
- Mainline Linux has `drivers/gpu/drm/panel/panel-samsung-s6e3ha0.c`
  (Exynos DRM) — same panel family, different SoC/DSI driver and
  possibly different module/gate init. **Not** copied here; treat as
  unverified reference only until cross-checked against the stock
  binary table.

## Kernel-binary extraction status

Decompressed stock Image is at hand (14,860,324 bytes). Attempts to
locate the LCM driver struct via the name string failed so far:

- Absolute-pointer scan for the string VA under six candidate kernel
  VA bases (PA `0x40000000±text_offset`, `0xFFFFFFC0…` variants): no hits.
- ADRP+ADD scan for the string page under the same bases: no hits.

So the kernel VA base assumed by those scans is wrong, or the string
is referenced only via a compared-at-runtime path (e.g. matched from
the `lcm=` cmdline with `strcmp` reached via ADRP to a different
anchor). Next steps, in order:

1. Recover the kernel VA base from the embedded kallsyms table
   (token-compressed symbol table near the end of the Image;
   `CONFIG_KALLSYMS` is typical on MTK vendor kernels). With `_text`
   and symbol addresses known, ADRP/absolute scans become anchored.
2. Alternatively pass the Image to a disassembler (capstone) and find
   the code comparing against the `lcm=` string; follow to the
   `lcm_driver` struct (name ptr + init fn ptr), then read the
   init function's command table (`{cmd, count, params[]}` entries
   in `.rodata`) and transcribe it here.
3. Cross-check any recovered sequence against mainline
   `panel-samsung-s6e3ha0` reset/exit/sleep command IDs for sanity.

## Feeds

- #40 (DSI host/MIPI PHY): TX bases above; PHY register programming
  still to be recovered from the same stock driver.
- #41 (OVL0→RDMA0 pipeline): OVL0/RDMA0 bases above; LK already
  configures this path on device (current AINAOS reuses LK's FB).
- #43 (backlight): PWM is typically via the panel's WLED registers in
  the same init table (brightness commands) — recovered with step 2.
