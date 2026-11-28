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
