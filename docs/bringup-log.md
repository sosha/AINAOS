# Bring-up log

One entry per hardware attempt. Include the exact image hash, the flash method,
and what was observed. An entry without a hash and a result is not an entry.

Format:

```
## YYYY-MM-DD — <short title>

- Device: BLU Pure XL, serial <redacted>, stock build <...>
- Image: <path>, sha256 <...>
- Flash: fastboot | mtkclient | SPFT, partition <...>
- Observed: <UART text / framebuffer / LED / nothing>
- Restore: <stock boot.img hash, Android boots: yes/no>
- Next: <...>
```

---

## 2026-11-28 — Repo pivot and ground truth

- Purpose changed from Linux/Halium/Lineage port to a bare-metal AArch64
  assembly OS. Plan written in `PLAN.md`.
- Stock `boot.img` parsed from `STUFF/ROMS/Blu_Pure_XL_Stock_Rom.zip`:
  - magic `ANDROID!`, kernel_size `0x629DA1`, kernel_addr `0x40080000`
  - ramdisk_size `0xD9001`, ramdisk_addr `0x44000000`, tags `0x4E000000`
  - page_size 2048, dt_size 0, cmdline `bootopt=64S3,32N2,64N2`
  - kernel gzip decompresses to 14,860,324 bytes
  - appended DTB at `0x623888`, size `0x6D19` (27,929 bytes)
- `lk.bin` recovered from `STUFF/ROMS/Gionee_E8_0301_T5391.zip`
  (271,128 bytes). Panel identified as `gn_smd_s6e3ha0_wqhd`
  (Samsung S6E3HA0, 1440×2560, DSI command mode).
- Correct partition table captured from the device GPT and the Gionee scatter.
  Old repo scatter was wrong (boot `0x1800000`, system `0x2800000`) and has been
  renamed `WRONG-DO-NOT-USE`.
- Correct scatter written to `device/blu-pure-xl/scatter.txt` with preloader
  disabled.
- Open: eMMC size, real RAM top, modem reservation, touch controller,
  LK `fb_base`, whether LK accepts an unsigned boot image.

## 2026-11-28 — Phase 0 hardware capture (pending)

- [ ] nvram backup + hash + second copy
- [ ] critical partition dumps
- [ ] eMMC size from `/sys/block/mmcblk0/size`
- [ ] `/proc/cmdline`, `/proc/meminfo`, `/proc/device-tree`, `dmesg`
- [ ] `getevent -l` touch identification
- [ ] restore test: stock boot.img → Android boots

## 2026-11-30 — Device online: rooted, full safety backup verified

- Device: BLU Pure XL, serial `<redacted>`, stock build
  `BLU/BLU_PURE_XL/BLU_PURE_XL:5.1/P0010UU/1442407219:user/release-keys`, mt6795.
- Access: USB ADB (VID 271D / Gionee). Device is rooted via **Magisk**
  (`su -> ./magisk`, `context=u:r:magisk:s0`), so full partition readback works.
- Method: `adb shell su -c 'dd if=/dev/block/platform/mtk-msdc.0/by-name/<p>
  of=/sdcard/ainaos-backup/<p>.img bs=4096'` then `adb pull`. Read-only; nothing
  was written to any critical area.
- Integrity: MD5 identical device↔PC for all 16 partitions. NVRAM second copy
  SHA-256 identical. SHA-256 recorded below.
- Backups: `backups/stock-20261130/` (git-ignored via `/backups/`) plus a second
  copy of nvram/protect1/protect2/seccfg in `%USERPROFILE%\AINAOS-nvram-second-copy\`.
- **No flash performed. Boot chain (BROM → preloader → LK) untouched.**

| Partition | Bytes | SHA-256 |
|---|---|---|
| proinfo | 3145728 | e15d3df7133fe35716b713ddab6d3f2acdaff172ac82912c329e2f1eb9296196 |
| nvram | 5242880 | 458decd56bb91835b4802b4fa01b8486853758e264ffffc7fc227fd86c2d8e24 |
| protect1 | 10485760 | ce671cd601b3d4ed06ac462cd74ae21911df4d8f835028ce70abcf4804a4bcd4 |
| protect2 | 10485760 | 0155a3cdca4398e3ca52d95a9169462b206b933fcda21ae9bedbb98c1319063a |
| seccfg | 262144 | 8a39d2abd3999ab73c34db2476849cddf303ce389b35826850f9a700589b4a90 |
| lk | 393216 | 1e336dcbdf2a9f9bd15c3766e8d7d4d0f9f95fd9813b2b19d83036ef7a580cc6 |
| boot | 16777216 | cf2b71c189bdff37da6a46dc9f115481b950142946069fe3f292627e8b2e47e4 |
| recovery | 16777216 | 76023e073bf5266e3b3edf83094154317f971f46f65f96528e5fc1477d727aab |
| secro | 6291456 | a01c6c6cf2f98f87644509cd7fc796df79f49b2f49ad2d0ce40ac41d772ed7ce |
| para | 524288 | d482f77e3f4f35298d6e30a03de2ca566b047769a733185ad35d8393b4ef3282 |
| logo | 8388608 | dbef688215262b8448376b75e92bff59d62f5a22712cb4f96b5a9d1401d9e03f |
| frp | 1048576 | ba05940669a37332ac6a826ec41ede495183ac3e8f5c22e912f32e4976b9d689 |
| expdb | 10485760 | 64387547180dce694850e527c25ad1bcf10cecc0c7a5cbaf7a960c47166400c8 |
| tee1 | 5242880 | 46b1afd797b82c99518c6ab6f25f160117879153789febf8cc418215c55b7b5f |
| tee2 | 12976128 | a704b2773547a8ebdb003f88d308a00572fdf44a2582348469825a72d3040e90 |
| flashinfo | 16777216 | 9b9477c846a9e36cec0c110198133b932f47b34688261906712d91853b7a2064 |

Live facts captured from the running stock system:

- `/proc/cmdline`: `console=tty0 console=ttyMT0,921600n1 root=/dev/ram
  vmalloc=496M slub_max_order=0 slub_debug=O androidboot.hardware=mt6795
  bootopt=64S3,32N2,64N2 lcm=1-gn_smd_s6e3ha0_wqhd fps=5886 vram=67108864
  sbc_flag=0 printk.disable_uart=1 ... androidboot.serialno=<redacted>
  androidboot.bootreason=power_key gpt=1`
  - **Correction:** the boot console is `ttyMT0` (UART0 `0x11002000`) at 921600
    8N1, not `ttyMT3`. UART0 is therefore the primary hardware debug candidate
    for the payload; keep UART3 `0x11005000` as a fallback.
  - `lcm=1-gn_smd_s6e3ha0_wqhd` confirms the S6E3HA0 QHD panel (1440×2560).
  - `vram=67108864` (64 MiB), `fps=5886`, `printk.disable_uart=1`.
- `MemTotal` = 2,775,776 kB (~2.65 GiB usable of the nominal 3 GB).
- eMMC `mmcblk0` = 122,142,720 × 512 B = 62,537,072,640 B (~58.2 GiB).
- Touch: `mtk-tpd` on `/dev/input/event4`; ABS_X 0..1440, ABS_Y 0..2560,
  tracking IDs 0..10 — confirms 1440×2560 and 10-point multitouch.
- Other input nodes: `fpc1020` (fingerprint), `gn-focus-key`, `gn_hall_key`
  (hall sensor), `ACCDET` (headset).
- i2c buses: bus0 {0x18,0x22,0x28,0x38,0x48,0x60,0x6c,0x6d,0x7f},
  bus1 {0x68,0x75}, bus2 {0x20,0x6b,0x7f}, bus3 {0x28,0x34,0x3a},
  bus4 {0x10 = AK4375 codec}.
- Live partition map matches `PLAN.md` §2.4 exactly (nvram=p2, boot=p7 16 MiB,
  recovery=p8, system=p16, cache=p17, userdata=p18).

### Backup completeness pass

A first pass covered the 16 GPT partitions needed to boot. A second pass closed
the gaps that the first one missed:

- **GPT itself**: `pgpt.img` (MBR + header + 32 entries, 17,408 B) and
  `sgpt.img` (backup entries + header, 16,896 B). `EFI PART` and the `0x55AA`
  MBR signature verified.
- **eMMC boot partitions**: `boot0.img` and `boot1.img` (4 MiB each). There is
  no `preloader` entry in the GPT; the preloader lives in `boot0` at offset
  2560 and matches `reference/firmware/preloader_gionee6795_lwt_l1.bin`
  (payload after its 512-byte `FILE_INFO` header) byte-for-byte until one
  build-string byte near the end. `boot1` is empty.
- **`/data/nvram`** (2.2 MiB, `data-nvram.tar.gz`): MTK radio data that is not
  in the `nvram` partition, including `md/NVRAM/NVD_IMEI/MP0B_001` (the IMEI
  record) and `md/NVRAM/CALIBRAT/*`.
- `system`, `cache`, `userdata` and `rpmb` are intentionally excluded; see
  `docs/hardware/device-backup-manifest.txt` for why.
- **Root tooling**: the device is rooted with Magisk 20.4 (20400) and also
  carries `mtk-su` (65,144 B) in `/data/local/tmp`. `mtk-su`, `magisk`,
  `magiskboot`, `magiskinit`, `busybox` and the Magisk scripts were copied to
  `backups/stock-20261130/root/`; MD5 matches device↔PC for all nine files.
- **RAM settled**: `/proc/iomem` reports System RAM
  `0x40000000–0xEBFFFFFF` (2.69 GiB) plus `0xF0200000–0xF1FBFFFF`, and
  `MemTotal` is 2,775,776 kB (2.65 GiB). The map extends past the 2 GiB
  boundary at `0xC0000000`, so this is the **3 GB** variant. The "RAM is 2 GB"
  claim in `blu-xl/README.md` is wrong; `PLAN.md` §1.2 and §3.5 and `README.md`
  are corrected.
- Manifest: `docs/hardware/device-backup-manifest.txt` (tracked) and
  `backups/stock-20261130/MANIFEST.sha256` (`sha256sum -c` compatible).
- Runbook: `docs/restore.md`.

Important consequence recorded there: the current `boot.img` is
Magisk-patched, so flashing replaces the only source of `su`. The on-device
`dd` restore path dies with it. **Prove fastboot works before the first flash.**

### Fastboot pre-flight — PASS (2026-11-30)

Run before any flash, while Magisk root is still available. Nothing was
flashed; this only proves the restore path exists.

- `adb reboot bootloader` → `fastboot devices` listed `FAQCJZGYSGQW6HEA`
  on the third poll (~15 s).
- `fastboot getvar product` → `GIONEE6795_LWT_L1` — matches the
  `preloader_gionee6795_lwt_l1.bin` name and confirms the board.
- `fastboot getvar version` → `0.5`.
- `fastboot reboot` → Android booted in ~40 s; `su -c id` still returns
  `uid=0(root) context=u:r:magisk:s0`; fingerprint unchanged
  (`BLU/BLU_PURE_XL/BLU_PURE_XL:5.1/P0010UU/1442407219:user/release-keys`).

Fastboot is therefore a valid restore channel. LK took ~15 s to enumerate, so
scripts must poll rather than assume instant presence.

### First QEMU boot — five real bugs, scheduler now alternates

The stage-1 payload ran to completion in QEMU for the first time and printed
`T1 T2 T1 T2 …` (10,985 of each in 4 s). Getting there required fixing five
defects that only a real run could expose. No hardware was touched.

| # | Symptom | Root cause | Fix |
|---|---|---|---|
| 1 | Boot stopped after the banner | `led_heartbeat` ended in `b 1b` (infinite loop) and `_start` called it with `bl` before `sched_init` | `led_heartbeat` is now a bounded busy-wait that returns; blinking belongs in the timer IRQ |
| 2 | Timer self-test printed 32 zeros | `uart_puthex` kept its value in `x2`, which `uart_putc` clobbers (`movz x2, #0x0900`), and printed LSB-first | value/count now live in callee-saved `x19`/`x20`; digits print MSB-first, 16 digits |
| 3 | `.bss` undefined on hardware | linker marks `.bss` `NOLOAD`, so LK leaves it uninitialized | `_start` zeroes `__bss_start..__bss_end` before any `.bss` use |
| 4 | `T2` once, then hang | `sched_init` used `str xzr, [x0, #TCB_TASK_ID]` — an 8-byte store at +136 that overwrote the 4-byte `state` field at +140 | `str wzr` (4-byte) at +136 |
| 5 | Alternation never switched back to 1 | `task_yield`'s `next = current == 1 ? 2 : 1` block had no `mov x4, #2` (label fall-through) | rewritten as `mov x4, #1; cmp x0, #1; b.ne 4f; mov x4, #2` |

Bug 4 was the subtle one: after `sched_init` zeroed the state, `task_create` saw
slot 0 as free, so task1 got TCB[0] and task2 got TCB[1]. The first yield then
"switched to task 1" — which was really task 2 — printing `T2`, and the next
switch restored TCB[1] (main's `park_main`, parked in `wfi`) and hung. The fix
makes task 0 stay `RUNNING` (then `IDLE` after its one handoff), so task1=TCB[1],
task2=TCB[2], and the steady state alternates 1↔2.

Timer, once the hex printer was fixed: `CNTFRQ_EL0 = 0x03B9ACA0` (62.5 MHz),
`udelay(1 ms)` measured ~1.14 ms — correct within polling granularity.

Next:

- Reboot the host to clear a stale WSL `ext4.vhdx` lock (`ERROR_SHARING_VIOLATION`,
  held by `vmmemWSL`, not killable without admin). Then `make build` in WSL.
- Pre-flight: `adb reboot bootloader` → `fastboot devices` → `fastboot reboot`.
  Do this before any flash, while root is still available.
- Point the hardware UART driver at UART0 `0x11002000` @ 921600 and add an LED
  heartbeat for the no-console case.
- Enter fastboot (LK `DOWNLOAD_BOOT`), flash **boot only**, and keep the stock
  `boot.img` + `recovery` for restore. Restore test still pending.

## 2026-12-08

### Restore path proven (#10)

- Pre-flight baseline over ADB (`FAQCJZGYSGQW6HEA`, model `PURE XL`, build `BLU_P0010UU_V19_GENERIC`, baseband `MOLY.LR9.W1423.MD.LWTG.MP.V40.P27, 2015/11/10 10:53`).
- `adb reboot bootloader` → `fastboot devices` (`unlocked: yes`, `product: GIONEE6795_LWT_L1`, `partition-size:boot: 1000000`).
- Flashed only `boot`:
  - Command: `fastboot flash boot backups/stock-20261130/boot.img`
  - Image SHA-256: `CF2B71C189BDFF37DA6A46DC9F115481B950142946069FE3F292627E8B2E47E4` (`16,777,216` bytes)
  - Result: `Sending 'boot' (16384 KB) OKAY [0.864s]`, `Writing 'boot' OKAY [0.649s]`, `fastboot reboot` `OKAY`.
- Post-restore verification:
  - `sys.boot_completed` reached `1`, launcher running (`com.gionee.amisystem/com.android.launcher2.Launcher`).
  - `service call iphonesubinfo 1` confirmed IMEI intact (`354899...887`).

### First custom AINAOS payload flash (#16 / #17)

- Verified `fastboot boot build/boot.img` is not supported on BLU Pure XL LK (`FAILED (remote: 'unknown command')`).
- Flashed only `boot`:
  - Command: `fastboot flash boot build/boot.img`
  - Kernel payload (`build/ainaos.mt6795.bin`) SHA-256: `1411051f5265b8e03f67130f2b81cf5bd6598a599218adb3e336623b5db080c7` (`34,096` bytes)
  - Boot image (`build/boot.img`) SHA-256: `837B9F10235B2BFB7D4DF9639716BCF833ABCDDA98F66E0AAB67C51BE9E984FF` (`36,864` bytes)
  - Result: `Sending 'boot' (36 KB) OKAY [0.154s]`, `Writing 'boot' OKAY [0.043s]`, `fastboot reboot` `OKAY`.
- Host USB check after 8 s: no preloader/fastboot/ADB re-enumeration (`adb devices` / `fastboot devices` empty); awaiting visual screen/LED report and fastboot re-entry for stock restore.
- Visual observation: phone boot-looped showing the BLU logo, followed by a dark screen (sometimes with a horizontal red line) before resetting back to the BLU logo.
- Root-cause diagnosis from LK (`backups/stock-20261130/lk.img`) and stock kernel (`backups/stock-20261130/boot.img`):
  1. Stock `boot.img` packages the ARM64 kernel as `Image.gz-dtb` (`gzip(payload) + 0xD00DFEED FDT`), and LK's `boot_linux_fdt` checks gzip decompression (`decompress kernel image fail!!!`) and appended FDT (`can't find device tree`). Raw uncompressed ELF-flat `ainaos.mt6795.bin` lacked both gzip framing and an appended FDT.
  2. MediaTek `TOPRGU` watchdog (`0x10007000`) must be disabled (`MTK_WDT_MODE = 0x22000000`) immediately after handoff, and the Samsung `gn_smd_s6e3ha0_wqhd` panel uses DSI command mode (`DSI_CMD_MODE`), requiring `DSI_CMDQ[0] = 0x002c3909`, `DSI_CMDQ_SIZE = 1`, `DSI_START = 0 -> 1` after drawing into `fb_base`.
- v2 fix built (`build/boot.img` SHA-256 `9737DCAC6B71EA335E299B98544FDC66669FDE0D4AAD1E784C71EA5BFE58AFCB`, `18,432` bytes via `--mtk-gz-dtb`):
  - Flashed via `fastboot flash boot build/boot.img` (`OKAY`, `18 KB`) and `fastboot reboot` (`OKAY`).
  - Result: **reboot loop eliminated** — device remained steadily on the BLU logo (`Frozen on the Blu Logo`) with no WDT reset. Confirms LK passed `boot_linux_fdt` and `_start` disabled `TOPRGU` (`0x10007000`).
  - Root causes identified for screen remaining on BLU logo:
    1. `drivers/uart.S` `path_16550` polled `LSR` `THRE` indefinitely; on `user/release-keys` (`printk.disable_uart=1`), an unclocked UART0 stalls `boot/start.S:137` before `platform_init` runs.
    2. `drivers/fb_lk.S` `fb_is_valid_ram` previously rejected `>= 0xF1FC0000`, excluding LK's reserved VRAM region at the top of 3 GiB DRAM (`0xEC000000..0xFFFFFFFF`). Also added `MM_MUTEX0` (`0x14020020`) + `OVL0_TRIG` (`0x1400C010`) before `DSI_START`.
- v3 built (`build/boot.img` SHA-256 `0AD1DDE55957398ED7EEACFE5CEA715CDA4449269988121C19584D1711088618`, `18,432` bytes).
  - Flashed via `fastboot flash boot build/boot.img` (`OKAY`, `18 KB`) and `fastboot reboot` (`OKAY`).
  - Result: **FIRST SILICON PIXELS CONFIRMED (#16 / #17)!** Display rendered the 4 horizontal test bands cleanly: **White, Yellow, Blue, Green** with no reboot loop.
  - Hardware pixel format confirmed from band colors (`0xFFFFFFFF` -> White, `0xFF00FFFF` -> Yellow, `0xFFFF0000` -> Blue, `0xFF00FF00` -> Green): **little-endian `RGBA8888` (`0xAABBGGRR`, bytes `R, G, B, A`)**.
  - Proves on physical MT6795 silicon: LK unpacked `--mtk-gz-dtb`, `_start` disabled `TOPRGU`, `uart_putc` bounded timeout avoided clock-gate hang, `mmu_init` enabled caches/MMU, `gic_init`/`timer_init` ran without 64-bit `Device-nGnRnE` alignment faults (#111), and `fb_lk_probe` + `fb_lk_draw_pattern` + `MM_MUTEX0`/`OVL0_TRIG`/`DSI_START` drove the `1440×2560` `gn_smd_s6e3ha0_wqhd` panel.
  - Next: restore `backups/stock-20261130/boot.img` and confirm stock Android boots cleanly to close #16.
- Post-test stock restore (#16):
  - `Volume Up + Power` -> TWRP recovery ADB (`FAQCJZGYSGQW6HEA recovery`) -> `adb reboot bootloader` -> `fastboot flash boot backups/stock-20261130/boot.img` (`16,384 KB` `OKAY`) -> `fastboot reboot` (`OKAY`).
  - Verified `sys.boot_completed=1`, launcher active (`com.gionee.amisystem/com.android.launcher2.Launcher`), IMEI intact (`354899...887`).


## 2026-12-09 — #108 expdb on-device probe + stock restore

- Device: BLU Pure XL, serial <redacted>, stock build
  `BLU/BLU_PURE_XL/BLU_PURE_XL:5.1/P0010UU/1442407219:user/release-keys`.
- Image: AINAOS MT6795 `boot.img` (probe builds via `make PLATFORM=mt6795 bootimg`).
- Flash: fastboot, partition `boot` only. Stock backup verified:
  `backups/stock-20261130/boot.img` sha256
  `cf2b71c189bdff37da6a46dc9f115481b950142946069fe3f292627e8b2e47e4`.
- Observed (probe v1, no UI re-render): AINAOS banner + slab-metro UI reached
  shell prompt twice (cold boot + power cycle). Later UART prints not visible
  (UI owns FB after `platform_init`).
- Observed (probe v2, UI re-render after `expdb_init`): eMMC/MSDC0 panel reads
  `INIT:0 RCA:0 BLK:0 CAPS:0 CFG:0x003A0099 STS:0x00000000 ERR:0x00000000 P60:0x00000000`
  — bit-identical to LK-leftover state. Host-side GPT simulation of the real
  on-device GPT (dumped via recovery dd) validates fully (header/array CRCs,
  `expdb` at LBA 156928 size 20480). Conclusion: failure is in the MMC layer —
  `mmc_init` never programmes the MSDC clock generator (`MSDC_PATCH_BIT`
  CKGEN_EN/SEL) after software reset, so CMD0 never reaches the card.
- expdb partition dump (TWRP recovery dd, host-decoded with
  `tools/expdb_decode.py`): `valid_records=0 corrupt=0 other_blocks=20480`
  after two AINAOS boots — identical to pre-flash baseline. #108 on-device
  record write NOT achieved; no hardware-success claim.
- Byte-compare of `boot` readback (/sdcard/boot-current.bin) vs flashed image:
  NOT captured (slow bs=1 dd interrupted). Flash itself reported OKAY both times.
- Restore: `fastboot flash boot backups/stock-20261130/boot.img` (16384 KB OKAY)
  via `adb reboot bootloader` from TWRP recovery; `fastboot reboot` OKAY.
  Stock Android boots; root/fingerprint/IMEI presence to be re-confirmed by user.
- Next: fix MSDC clock programming in `mmc_init` (set CKGEN_EN/SEL in
  MSDC_PATCH_BIT 0x60 + divider/mode in MSDC_CFG after reset), re-verify with
  two-boot expdb dump expecting seq 1+2 boot records corrupt=0.

## 2026-12-09 — Default-boot boot.img flash (main 61b7fbf)

- Device: BLU Pure XL (serial <redacted>), stock build P0010UU via adb.
  Image: `make PLATFORM=mt6795 bootimg` from main `61b7fbf` (default boot =
  PID 1 init + EL0 shell fallback `{sh}`; SYS_AINA_MKDIR/RENAME; 8 KiB
  `/init.conf` cap), sha256
  `cd4835d40705f7a2e1deccfb03c92fc4257cde44bd0a31189f5e21f87ef05efe`.
  Stock backup re-verified before flash: `backups/stock-20261130/boot.img`
  sha256 `cf2b71c1…47e4` (unchanged).
- Flash: `adb reboot bootloader` → `fastboot flash boot build/boot.img`
  (38 KB OKAY, `boot` partition only) → `fastboot reboot` OKAY.
- Observed (photo `mmc2.jpeg`, 2026-12-09 15:32): slab-metro dashboard
  reached; boot-log tile stops at `FB: active base=0x00000000F1FC0000`
  (end of `platform_init`). eMMC/MSDC0 tile unchanged from probe v2
  (`INIT:0 RCA:0x0000 BLK:0 CAPS:0 CFG:0x003A0099 STS:0 ERR:0 P60:0`) —
  values are the one-time `platform_init` render, before `mmc_init`.
- Not observable on screen: everything after `platform_init` is UART-only
  (UI owns FB), and there is no USB-UART adapter (#111). `expdb_init`
  returning on hardware was already proven by probe v2, and the remaining
  path (`sched_init` → `init_selftest_setup` → PID 1) is the QEMU-proven
  platform-independent code; mount is expected to fail cleanly (#108) and
  the EL0 shell to block on UART0 RX. **PID 1 / shell reach on hardware is
  therefore likely but NOT directly confirmed — no hardware-success claim.**
- Decision: leave AINAOS flashed as the test target. Restore path while
  AINAOS runs (no adb): hold Vol-Down + Power for fastboot, then
  `fastboot flash boot backups/stock-20261130/boot.img`.
- Next for direct on-device proof: MSDC clock fix (#108) and/or a build
  mirroring UART output to the FB console after `platform_init` (output
  only; shell input still needs UART RX, #111).

## 2026-12-09 - #108 MSDC remap two-boot expdb check (main b22b5ac), stock restored

- Device: BLU Pure XL (serial <redacted>), found in recovery (adb root shell)
  at session start. Image: `make PLATFORM=mt6795 bootimg` from main `b22b5ac`
  (#108 feat `255159d` + docs `3eaea29`), sha256
  `68c09dc0d0fccf19431363a3bdb9b45a5c3766ee3b5e259ed85d1ad49fb458c2`
  (payload `efbfe712...`). Includes two final-review fixes: MSDC divider
  clamp (`csinc` incremented every non-zero divisor; now div0->1 only, so
  400 kHz = div125 and 25 MHz = div2 from 200 MHz) and CMD1 OCR arg
  corrected to `0x40FF8000` (HCS; old movk sequence overwrote the low
  half and never set bit 30).
- Tests before flash: `tests/unit/test_mmc.sh` PASS; `make test` and
  `make PLATFORM=mt6795 test` 31 PASS each (clean sequence; running the
  mt6795 suite immediately after source edits trips a pre-existing harness
  flaw - QEMU-only sub-builds inherit `PLATFORM=mt6795` via MAKEFLAGS -
  unrelated to #108).
- Baseline: recovery `dd` of `expdb`
  (`/dev/block/platform/mtk-msdc.0/11230000.MSDC0/by-name/expdb` ->
  `mmcblk0p13`) decoded 0 valid / 0 corrupt (all zero blocks).
- Flash: `adb reboot bootloader` -> `fastboot flash boot build/boot.img`
  (38 KB OKAY, `boot` only) -> `fastboot reboot`. Boot 1 photo
  (`latest.jpeg`): dashboard reached, boot-log tile stops at
  `FB: active base` (end of `platform_init`, as before). The MSDC tile is
  rendered inside `platform_init`, *before* `expdb_init`, so its
  `INIT:0` / LK-leftover `CFG:0x003A0099` values are not evidence either way.
- Boot 2 via `fastboot reboot` (Vol-Down + Power), then recovery `dd`:
  expdb dump is **byte-identical to baseline**; decoder reports
  `valid_records=0 corrupt_records=0`. **Result: #108 on-device record
  write still NOT achieved after two boots** - the `mmc_init`/`expdb_init`
  path still fails silently on hardware (errors are UART-only; no adapter,
  #111). No hardware-success claim.
- Suspects for the next iteration (unverified): the inherited SD-style
  CMD8 before CMD1 (on eMMC, CMD8 is SEND_EXT_CSD; vendor eMMC init goes
  CMD0 -> CMD1 directly and a wedged data/idle state would fail CMD1's
  pre-wait); BLKSZ=512 set on non-data commands (vendor uses 0); TOPCKGEN
  mux read/re-mux; GPT locate after a successful init. Next probe: drop
  CMD8, vendor-exact rawcmd BLKSZ, and mirror the `mmc_init` rc to the FB
  console after `expdb_init`.
- Restore (user request): `adb reboot bootloader` ->
  `fastboot flash boot backups/stock-20261130/boot.img` (16384 KB OKAY;
  stock backup re-verified sha256 `cf2b71c1...47e4`) -> `fastboot reboot`.
  Stock Android boots: adb `device` state, `ro.product.model=PURE XL`,
  build `P0010UU`. Device left on stock Android.

## 2026-12-09 - Custom LK boot logo replaces BLU splash (logo partition)

- Device: BLU Pure XL (serial <redacted>), stock Android running at start.
- Image: `tools/make_logo.py` splices a zlib stream into slot 0 of the
  stock `logo` partition image (`backups/stock-20261130/logo.img`,
  sha256 `dbef6882...`): headers, offset table and images 1..89 stay
  byte-identical, only image 0 (1440x2560 RGBA8888) is replaced.
  v1 (DejaVu design) sha256 `c3e0cc10...`; v2 (Gucina: "aina" Bold /
  "os" Regular, tagline "Aina Is Not An Os") sha256 `e2430a71...`.
  Format and procedure: `docs/hardware/boot-logo.md`.
- Flash: `adb reboot bootloader` -> `fastboot flash logo`
  (8192 KB OKAY) + `fastboot flash boot build/boot.img` (38 KB OKAY,
  AINAOS `68c09dc0...`) -> `fastboot reboot`.
- Observed: user-confirmed the splash flashes briefly at power-on and
  the phone boots straight into AINAOS - too fast to photograph, no BLU
  linger (LK does not dwell on the logo). v2 reflash (logo-only, OKAY)
  rebooted into AINAOS the same way.
- Restore: `fastboot flash logo backups/stock-20261130/logo.img`.

## 2026-12-10 - Gucina dashboard wordmark (boot) + charge-slot mapping

- Image: `make PLATFORM=mt6795 bootimg`, sha256 `728dc622...`
  (payload `4f761745...`). Hero "ainaos" now a baked Gucina bitmap
  (380x87 1-bpp, `drivers/fb_wordmark_data.S` via
  `tools/gen_fb_wordmark.py`; `fb_draw_wordmark` in `fb_font.S`;
  aina=COL_MUTED, os=COL_PAPER at (48,96), caption y 176->200).
  `make test` + `make PLATFORM=mt6795 test`: 31 PASS each, no FAILs.
- Flash: `adb reboot bootloader` -> `fastboot flash boot` (40 KB OKAY)
  -> `fastboot reboot`. Dashboard photo pending (static screen).
- Logo slot map completed host-side from the stock backup (see
  `docs/hardware/boot-logo.md`): slot 1 second full logo; slots 2..50
  856x856 charge frames (1 full + 4 bands x 12 wave frames); 51..83
  digit glyphs; 84 over-voltage; 85 "Charging"; 86 "Power is low";
  87 near-black; 88/89 temp-paused warnings.
  `tools/make_logo_charge.py` built branded charge image
  `7b9724f2...` (all slot fits + round-trips verified), flashed
  logo-only (8192 KB OKAY) with the phone left in fastboot for
  user-run boot + off-mode charging tests (photos pending).

## 2026-12-10/11 — MMC + stage-2 boot verified on hardware (TWRP dd)

- Device: BLU Pure XL (<redacted>), stock Android at start (`boot` p7
  `cf2b71c1...`). Method: TWRP adb `dd` to `by-name/boot` (p7) with
  readback prefix-hash verification; preloader (`boot0`) never written.
- Observed: after the CNTPCT_EL0-freeze PMU-timer fallback and the MSDC
  divider csinc fix, `mmc_init` completes on hardware (stage 9, rc=0,
  OCR `0xC0FF8000`, hclk 200 MHz); GPT parses; a valid cache stage-2
  blob CRC-verifies and jumps to `0x46200000`; a corrupted cache header
  falls back to the built-in payload; expdb dump valid=2 corrupt=0.
  Charge UI verified on device: orange bolt/colours after the BGRA
  emit swap (#120), digit glyphs on matched backgrounds (#122).
- Touch presence confirmed: sysfs `2-0020` on I2C bus 2, kernel driver
  `synaptics_dsx_i2c` + `mtk-tpd`, F12 absolute reporting.
- Restore: stock `boot` (p7) rewritten via TWRP dd, full-partition
  readback `cf2b71c1...`, Android verified booting
  (`sys.boot_completed=1`). AINAOS charge logo intentionally kept on
  `logo` (p11, `63c70dcc...`); stock logo `dbef6882...` left in backup.
- Next: device session for PDT photo-read (#45), GUI pixels (#125),
  splash v4 + charge photos, silicon LLM tok/s (#70) — under #137.

## 2026-12-12 — Host-side only (no device): review fixes + EL0 draw

- Device: unavailable (in use as stock Android daily driver).
- Image: `build/boot.img` at HEAD `0eec988`, sha256 `d9ebfbc4...`
  (57,344 B; reproducible — rebuild verified byte-identical);
  `build/logo-ainaos-charge.img` sha256 `6ad551e8...` (not flashed).
- Observed (QEMU): PDT dump hang fixed (`5ef8f4a`, LR save in
  `pdt_emit`); splash v4 generated (red "just ^" correction,
  `32bc7e2`); clock FB-mirror/set-semantics/alarm fixes (`4093bda`);
  `parse_dec` overflow saturation + splash font-portability
  (`a637b7a`, closes #141); eMMC fake-store guards + programmed-clock
  recording (`ac45d1f`); TOPRGU fallback gated to MT6795 builds
  (`b1843b0`); EL0 framebuffer draw proven end-to-end with QEMU
  fake-FB mode published at boot (`0eec988`, #56).
- Tests: targeted QEMU re-runs PASS (test_clock, test_el0, test_el0sh,
  test_fb, test_gui, test_lumen_home, test_touch_home, test_mmc,
  test_reset, test_logo120, test_stage2full, test_shell).
- Restore: n/a (nothing flashed).
- Next: Tier-1 device session (#137) when the phone is available;
  capture checklist in `docs/bringup/README.md`.

## 2026-12-13 — Tier-1 device session: Lumen hang, keypad, REGDUMP

- Device: BLU Pure XL (FAQCJZGYSGQW6HEA), TWRP dd flash with readback
  sha256 verification on every write.
- Images: kernshell boot `c08890a9...` (51,200 B) on p7; logo
  `abe1bfc6...` (lowercase "charging") on p11.
- Root causes fixed:
  - Lumen boot hang: `fb_blend_fill` loaded 32-bit `g_fb_stride` as 64-bit,
    merging `g_fb_ovl_en` (=1 on HW) into the stride high half (~4 GiB
    stride, abort on tab-bar row 1). QEMU masked it (ovl_en=0); regression
    test pokes ovl_en=1 before rendering.
  - AA glyph garbling: `fb_draw_char_aa` paint loop clobbered the glyph
    row-byte register w11 with its sx counter x11. Reload per column.
  - Lumen colors byte-swapped (RGB hex into AABBGGRR words); corrected.
    Bottom nav bar removed (hardware buttons below panel); tiles full height.
  - Kernshell keypad dead: shell idle loop only polled keys when UART RX
    IRQ was disabled, but MT6795 boot enables it (INTID 123) so the wfi
    branch starved `kpd_poll`. Poll is now unconditional before wfi.
    Both UART RX drain loops bounded (64); the 16550 drain was unbounded
    on a stuck DR bit. Permanent boot-stage expdb logs in the start.S
    default branch (bisected: start.S logs are the active ingredient;
    shell FB markers unnecessary). INTID in x0 preserved across the
    pre-uart_rx_init log (clobbering it routed SGI3; caught by test_gui).
  - Clock ungates from stock mt_clkmgr.h (PERI_PDN0_CLR 0x10003010,
    write-mask = ungate): UART0 bit19 in uart_init, I2C0-4 bits 23-27 in
    i2c_init, KP INFRA bit16 (INFRA_PDN_CLR 0x10001044) in kpd_init.
- Observed on HW (3 consecutive boots): Lumen HOME correct; short VolDown
  moves focus; LONG -> Diagnostics; LONG -> fullscreen console; LONG ->
  back. REGDUMP TIMECON0-3 bit-exact vs Android ground truth
  (090E0607 / 1C230A1C / 0B240000 / 000E1C05); PERI_STA=0x10000000 (only
  AUXADC gated). LLM daemon runs on-device (pid=2, AINA:OK SYS.INFO).
- Still open: touch I2C2 rc=-110 / PDT I2CERR despite ungated I2C2 clock
  (pinmux/base/timing next, #45). Charging bolt screen static +
  "charging" text verified; wave animation (slots 3-50) does not play —
  separate LK off-mode item.
- Tests: test_lumen_home PASS (ovl_en=1 + AA pixel regressions),
  test_fb PASS, test_gui PASS.
- Restore: stock p7 `cf2b71c1...` via TWRP dd after session; lowercase
  charging logo kept on p11.
