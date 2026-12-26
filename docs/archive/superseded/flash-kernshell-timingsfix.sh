#!/bin/sh
# Flash the flashable kernshell (I2C timing fix) to p7 (boot partition).
# Build it first with: make PLATFORM=mt6795 kshellimg
# Expected image: build/boot-kshell.img, 53,248 bytes
# SHA256: 7eaead33431163362bb5ba9e023c7b448a669979be3fbfc4c7c10850d9651c1e
# Run from TWRP recovery terminal.

IMG=/sdcard/ainaos-stock/boot-kshell.img

echo "=== Flashing kernshell (timing-fixed) ==="
echo "Image: $IMG"
sha256sum "$IMG"

# Flash to p7
dd if="$IMG" of=/dev/block/mmcblk0p7 bs=4096
sync

echo "=== Verifying flash (first 13 blocks) ==="
dd if=/dev/block/mmcblk0p7 of=/sdcard/p7-verify.bin bs=4096 count=13
sync
sha256sum /sdcard/p7-verify.bin

echo "=== Done ==="
echo "Both hashes must match before rebooting."
