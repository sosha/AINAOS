#!/bin/bash
# Push logo file to device
cd /mnt/d/Documents/AINAOS
cp build/logo-ainaos-charge.img build/logo-charge.bin
./build/logo-charge.bin | /mnt/c/Program\ Files/platform-tools/adb.exe push /dev/stdin /sdcard/ainaos-stock/logo-ainaos-charge.img