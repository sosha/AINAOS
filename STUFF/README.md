# STUFF/ - local flash toolkit (untracked)

Do not commit. Large drivers/tools, Windows-only.

Contains:
- `MediaTek_Preloader_USB_VCOM_Drivers_Setup_Signed.zip`, `android-vcom-driver/`, `android-cdc-driver/`, `MTK-Driver-*`, `mtk-usb-all-driver-*` - need one working VCOM set for SP Flash Tool
- `SP_Flash_Tool_v6.2216_Win.zip`, `SP_Flash_Tool_V6.2404_Win.zip`, `SP_MDT_*` - flash/readback
- `platform-tools-latest-windows/` - adb/fastboot
- `Kingo+ROOT_4.7.0_APKPure.apk`, `Mtk_Droid_Tool*/` - root + NVRAM backup
- `twrp-3.1.0-0-x2xtreme.img`, `lineage-recovery.img` - recovery candidates (do NOT assume; test before use)

This directory is **local-only** and is ignored by git except this README.
See `docs/safety.md` for safety rules and `docs/operations/flash-and-restore.md`
for the flashing/restore procedure. Any file containing real IMEIs
(e.g. `vivo2027_specs.md` in `C:\Users\user\AppData\Local\AINAOS-local-secrets\`) must be quarantined outside the repository and never committed.