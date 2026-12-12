# S6E3HA0 panel init — recovered from stock kernel (#39)

Status: **recovered**. The DSI init-command sequence below was
transcribed from the stock kernel's `gn_smd_s6e3ha0_wqhd` LCM driver
(`lcm_init`, disassembled — see "Recovery method"). Panel identity,
framebuffer geometry and the DISPSYS/MIPI register map come from
stock artifacts. Programming the panel from this sequence still
needs the DSI host/PHY programming of #40/#41; command IDs, order
and delays here are exact as shipped.

## Panel identity

- `/proc/cmdline` (stock runtime dump, `docs/hardware/stock-runtime/cmdline.txt`):
  `lcm=1-gn_smd_s6e3ha0_wqhd` — Samsung S6E3HA0, WQHD 1440×2560.
- Stock kernel Image contains the name string at fileoff `0xB9B1B8`.

## Framebuffer geometry (stock mtkfb)

From `docs/hardware/stock-runtime/fb.txt`:

```
name=mtkfb
virtual_size=1440,10240
stride=5760
bits_per_pixel=32
modes=U:1440x2560p-0
```

## DTB register map (extracted from stock boot.img)

Stock `boot.img` (unpatched, `reference/firmware/boot.img`) carries a
gzip kernel (14,860,324-byte Image) plus an appended DTB (27,929
bytes at kernel-blob offset 6438161). Decompiled with `dtc` 1.6.1;
display-relevant nodes:

| Block | Base | Size |
|---|---|---|
| DISPSYS (aggregate) | 0x14000000 | 0x1000 + siblings |
| DISP_OVL0 | 0x1400C000 | 0x1000 |
| DISP_OVL1 | 0x1400D000 | 0x1000 |
| DISP_RDMA0/1/2 | 0x1400E000/0x1400F000/0x14010000 | 0x1000 |
| DISP_WDMA0/1 | 0x14011000/0x14012000 | 0x1000 |
| DISP_COLOR0/1 | 0x14013000/0x14014000 | 0x1000 |
| DISP_AAL | 0x14015000 | 0x1000 |
| DISP_GAMMA | 0x14016000 | 0x1000 |
| DISP_MERGE | 0x14017000 | 0x1000 |
| MIPI_TX0 | 0x10215000 | 0x1000 |
| MIPI_TX1 | 0x10216000 | 0x1000 |
| MIPI_RX_ANA_CSI0/1/2 | 0x10217000/8/9 | 0x1000 (camera RX) |
| DSI_TE_1 eint | — | `mediatek, DSI_TE_1-eint` |

Reproduce: split the boot.img kernel blob at the `d00dfeed` magic,
trim to 27,929 bytes, `dtc -I dtb -O dts`. The DTB has no panel init
commands (MTK LCM init lives in the kernel driver, selected by the
`lcm=` cmdline string).

## Recovery method (stock kernel Image)

1. Decompress the gzip kernel from `reference/firmware/boot.img`.
2. Decode the embedded kallsyms table (addresses at fileoff
   `0xA33200`, 55,491 symbols; names at `0xA9FA00`; markers at
   `0xB47600`; token table at `0xB47D00`). VA↔fileoff delta is a
   uniform `+0x80000` (`VA = 0xFFFFFFC000000000 + 0x80000 + fileoff`)
   once anchored via `linux_banner` (rodata) — the Image packs
   sections while VA aligns them, bridged by the `text_offset`.
3. The panel-name string VA (`0xFFFFFFC000C1B1B8`) is referenced by
   absolute pointer at fileoff `0xD8F528`: the `lcm_driver` struct.
   Fields match the MTK layout exactly (`set_util_funcs` +0x08,
   `get_params` +0x10, `init` +0x18, `suspend` +0x20, `resume` +0x28,
   `init_power` +0x30, `suspend_power` +0x38, `resume_power` +0x40,
   `update` +0x48), confirming identity.
4. `lcm_init` (VA `0xFFFFFFC000386B50`) is straight-line code:
   GPIO reset, `mdelay`s via the util-func table, and DSI short
   writes via `util[+80]` (send_cmdq) with a stack cmdq buffer.
   Each send packs one u32: `[0x00][DI][CMD][PARAM0]` little-endian
   (DI `0x05` = DCS short write, 0 params; `0x15` = 1 param).

## Init sequence (lcm_init, transcribed)

Reset pin is GPIO6 (`0x8000006A` in MTK GPIO enum encoding):

| Step | Action | Detail |
|---|---|---|
| 1 | GPIO6 mode/dir/out | mode=GPIO(0), dir=OUT(1), out=HIGH(1) |
| 2 | delay | mdelay(10) |
| 3 | GPIO6 out=LOW | reset asserted |
| 4 | delay | mdelay(15) |
| 5 | GPIO6 out=HIGH | reset released |
| 6 | delay | mdelay(10) |
| 7 | DSI send | cmd `0x11` Sleep Out (DI 0x05, no params) |
| 8 | delay | mdelay(20) |
| 9 | DSI send | cmd `0x35` TE On (DI 0x15, param 0x00) |
| 10 | DSI send | cmd `0x53` Write CTRL Display Brightness (DI 0x15, param 0x20) |
| 11 | DSI send | cmd `0x51` Write Display Brightness (DI 0x15, param 0x00) |
| 12 | DSI send | cmd `0x55` Write CABC Minimum Brightness (DI 0x15) — param `0x00`, or `0x02` if util-func field at +192 == 1 |
| 13 | delay | mdelay(120) |
| 14 | DSI send | cmd `0x29` Display On (DI 0x05, no params) |

Raw cmdq words (little-endian u32 as stored): `0x00110500`,
`0x00351500`, `0x20531500`, `0x00511500`, `0x00551500` (or
`0x02551500` when util+192==1), `0x00290500`.

Panel power rails are separate (`lcm_init_power`, VA
`0xFFFFFFC0003869F0`, called by the framework before `init`);
backlight level changes go through `lcm_setbacklight_cmdq`
(VA `0xFFFFFFC0003868E4`), not this sequence.

## get_params (lcm_get_params, VA 0xFFFFFFC000386D08)

Fills a 736-byte zeroed struct. Nonzero fields written:

| Offset | Value | Likely meaning |
|---:|---:|---|
| +0 | 2 | type = DSI |
| +8 | 3 | |
| +12 | 1 | |
| +16 | 1440 | width |
| +20 | 2560 | height |
| +368 | 4 | DSI data lanes (in DSI sub-struct) |
| +384 | 2 | DSI mode/format flags |
| +392 | 2 | |
| +400 | 256 | |
| +484 | 1 (byte) | |
| +492 | 1 (byte) | |
| +532 | 390 | |
| +544 | 3 | |
| +556 | 1 | |
| +564 | 1 | |
| +632 | 1 | |

Offsets past +368 are the DSI sub-structure (lane count 4 at +368 is
the confident read); exact field names need the MTK 3.10
`lcm_params` definition to label the rest — values above are exact.

## Feeds

- #40 (DSI host/MIPI PHY): TX bases from the DTB table; PHY register
  programming still to be recovered from the stock DSI/PHY driver.
- #41 (OVL0→RDMA0 pipeline): OVL0/RDMA0 bases above; LK already
  configures this path on device (current AINAOS reuses LK's FB).
- #43 (backlight): brightness commands `0x51`/`0x53`/`0x55` above;
  runtime level via `lcm_setbacklight_cmdq`.
