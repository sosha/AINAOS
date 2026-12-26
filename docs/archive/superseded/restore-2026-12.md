# Restore runbook

Everything needed to put the BLU Pure XL back to stock is in
`backups/stock-20261130/` (git-ignored). Hashes are in
`docs/hardware/device-backup-manifest.txt`.

The project writes **one partition: `boot`**. Nothing else should be touched
during bring-up.

---

## 0. The one thing that bites

The device's current `boot.img` is **Magisk-patched**. That is where `su`
comes from. Flashing any other `boot.img` removes root, so the on-device
`dd` path is gone and restore must go through **fastboot** or **mtkclient**.

Therefore, before the first flash, prove the restore path works:

```powershell
adb reboot bootloader
fastboot devices          # must list the serial
fastboot reboot           # back to Android, root still intact
```

**Status: verified 2026-11-30.** `fastboot devices` listed the device after
~15 s (LK is slow to enumerate — poll, don't assume), `getvar product`
returned `GIONEE6795_LWT_L1`, and `fastboot reboot` came back to Android with
root intact. See `docs/bringup-log.md`.

If `fastboot devices` is empty, do **not** flash anything until an alternative
(BROM/mtkclient) is confirmed.

## 1. Verify the backups

```bash
cd backups/stock-20261130
sha256sum -c MANIFEST.sha256
```

All 20 entries must read `OK`. The manifest in
`docs/hardware/device-backup-manifest.txt` lists what each file contains.

## 2. Restore the boot partition

Fastboot (preferred):

```powershell
fastboot flash boot backups\stock-20261130\boot.img
fastboot reboot
```

mtkclient, if fastboot is unavailable:

```bash
python mtk.py w boot backups/stock-20261130/boot.img
python mtk.py reset
```

SP Flash Tool, last resort: load the scatter, tick **only `boot`**, and make
sure `preloader` is unchecked.

Two valid images:

| Image | sha256 | Result |
|---|---|---|
| `backups/stock-20261130/boot.img` | `cf2b71c1…47e4` | Android + Magisk root |
| `reference/firmware/boot.img` | `237b7273…59d0` | Android, no root |

Prefer the first: it restores root and therefore the `dd`/backup workflow.

Root tooling is in `backups/stock-20261130/root/`: **Magisk 20.4 (20400)**
(`magisk`, `magiskboot`, `magiskinit`, `busybox`, `boot_patch.sh`,
`util_functions.sh`, `addon.d.sh`) plus `mtk-su`, the MediaTek temporary-root
tool found in `/data/local/tmp`. If a restored `boot.img` somehow boots without
root, `mtk-su` is the fallback for this kernel, and Magisk can be re-applied to
the stock image with `magiskboot` + `boot_patch.sh` from the same folder.

On-device restore (only while Android with root is still running):

```bash
adb push boot.img /sdcard/
adb shell su -c 'dd if=/sdcard/boot.img of=/dev/block/platform/mtk-msdc.0/by-name/boot bs=4096'
adb reboot
```

## 3. Confirm recovery

1. Android boots to the launcher.
2. IMEI is present: dial `*#06#`, or
   `adb shell 'su -c "ls -l /data/nvram/md/NVRAM/NVD_IMEI/"'` returns
   `MP0B_001`.
3. `adb shell getprop ro.build.fingerprint` still shows
   `BLU/BLU_PURE_XL/BLU_PURE_XL:5.1/P0010UU/1442407219:user/release-keys`.

## 4. Never flash

`preloader`/`boot0`/`boot1`, `lk`, `tee1`, `tee2`, `secro`, `nvram`,
`protect1`, `protect2`, `seccfg`. Writing any of these is how the device
becomes hard to recover. They are backed up only for disaster recovery.

## 5. Disaster recovery: boot chain

Only relevant if something other than this project wrote the boot chain.
The preloader lives in `boot0` at offset 2560 (see the manifest). Restore with
mtkclient in BROM mode:

```bash
python mtk.py w boot0 backups/stock-20261130/boot0.img
python mtk.py w lk    backups/stock-20261130/lk.img
```

NVRAM/IMEI, if a bad flash damages radio data:

```bash
python mtk.py w nvram    backups/stock-20261130/nvram.img
python mtk.py w protect1 backups/stock-20261130/protect1.img
python mtk.py w protect2 backups/stock-20261130/protect2.img
```

`/data/nvram` (IMEI record `MP0B_001` + calibration) is in
`data-nvram.tar.gz`; unpack to `/data` with root if Android still boots.

## 6. Not backed up, on purpose

`system` (reinstallable from the ROM zip), `cache` (disposable), `userdata`
(user data, ~55 GB) and `rpmb` (unreadable without the RPMB key). None are
needed to recover the boot chain.
