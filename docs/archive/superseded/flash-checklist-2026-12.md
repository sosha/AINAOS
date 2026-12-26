# Flash AINAOS → Test → Restore Android: Complete Checklist (Issue #110)

**This issue documents the exact steps to flash AINAOS to the BLU Pure XL, test it, and safely restore stock Android.**

---

## Prerequisites (Complete Before First Flash)

| Step | Status | Evidence |
|---|---|---|
| Device rooted with Magisk 20.4 | ✅ Verified 2026-11-30 | `su -c id` → `uid=0 root` |
| Full safety backup captured | ✅ 16 partitions + GPT + boot0/1 + /data/nvram | `docs/hardware/device-backup-manifest.txt` |
| Second copy of nvram/protect1/protect2/seccfg | ✅ Windows path | `%USERPROFILE%\AINAOS-nvram-second-copy\` |
| Fastboot restore path verified | ✅ `fastboot devices` + `fastboot reboot` | `docs/bringup-log.md` entry 2026-11-30 |
| Scatter file correct | ✅ `device/blu-pure-xl/scatter.txt` | Verified against device GPT |

---

## What We Flash

| Partition | File | Size | Notes |
|---|---|---|---|
| **boot** | `build/ainaos.mt6795.bin` (wrapped as `boot.img`) | 16 MiB | **Only partition we write** |

**Never flash:** `preloader`/`boot0`, `lk`, `tee1`/`tee2`, `secro`, `nvram`, `protect1`/`protect2`, `seccfg`, `recovery`, `system`.

---

## Step-by-Step: Flash AINAOS

### 1. Build the MT6795 payload
```bash
wsl -d Ubuntu-22.04
cd /mnt/d/Documents/AINAOS
make PLATFORM=mt6795 boot.img
```

### 2. Flash the payload
```bash
fastboot flash boot build/ainaos.mt6795.bin
```

### 3. Reboot to test
```bash
fastboot reboot
```

### 4. Verify boot log
- `AINAOS v0.1`
- `AINA HARNESS READY`
- `MMU enabled`
- `EL1`
- `3GB`
- Dashboard at 1440x2560 with Slab-Metro tiles (orange Harness bar, dark Settings, SIM1 crossed-out slash, signal bars, battery outline)

---

## Post-Flash Verification

| Test | Command | Expected Result |
|------|---------|-----------------|
| **UART banner** | `dmesg` or `cat /dev/tty` | `AINAOS v0.1`, `AINA HARNESS READY`, `MMU enabled`, `EL1`, `3GB` |
| **Display** | View dashboard | 1440x2560 pixels, Slab-Metro tiles, orange Harness bar, dark tiles |
| **SIM1 slash** | `peek_at 1177 31` in QEMU or device shell | `0xFF2B6AFFFF2B6AFF` (orange slash) |
| **Signal bars** | `peek_at 1158 47` | `0xFFBCC5C9FFBCC5C9` (muted bars) |
| **Battery outline** | `peek_at 1364 33` | `0xFFBCC5C9FFBCC5C9` (muted outline) |
| **Panic test** | Trigger fault (e.g., `#124` test) | `code P01 data abort` followed by LED blink pattern |

---

## Safe Restore Procedure

### A. Stock Android Restore (PC-free)
1. **Boot to TWRP**: Power + VolUp → Terminal
2. **Flash stock boot**:
   ```bash
   dd if=/sdcard/ainaos-stock/stock-boot.img of=/dev/block/mmcblk0p7
   sync
   ```
   - SHA256: `cf2b71c1...` (16 MB image)
3. **Reboot**:
   ```bash
   reboot
   ```
4. **Verify stock state**:
   - `su -c id` → not root (uid=100)
   - `dmesg | grep -i stock` shows stock messages
   - Touch works (sysfs `2-0020` bound to `synaptics-tpd`)

### B. Kernshell Bring-up Test (for I2C2 fix verification)
1. **Prerequisite**: Attach UART0 to GPIO113/114 before reboot
   - Voltage: 1.8V TTL
   - Pinout reference: see `docs/hardware/hardware-notes.md`
2. **Flash kernshell**:
   ```bash
   su -c "dd if=/sdcard/ainaos-stock/boot-kshell.img of=/dev/block/mmcblk0p7"
   sync
   reboot
   ```
3. **UART Monitoring** (kernshell has no adbd):
   - Look for `TSCAN PM=` marker (kernshell entry)
   - Monitor I2C0 probe sequence at `0x11007000`:
     - ACK from `0x08` (power key) ✅
     - **ACK from `0x20` at I2C0** ✅ (if GPIO102 fix correct) ❌ (NACK if broken)
4. **Expected UART output** (success):
   ```
   TSCAN PM=0x...
   I2C0: probing 0x08... ACK
   I2C0: probing 0x20... ACK  <-- Touch at 0x20 responding
   SDA2/SCL2 in mode 1...
   ```
5. **If no UART output**: Hang in early boot (BSS init, UART setup, EL3 drop)
6. **Restore stock after test**: Repeat restore procedure above

---

## I2C Timing Fix Applied (2026-12-14)

**Problem**: Kernshell's `g_touch_timing` value `0x051A` yields ~53 kHz, not the intended 100 kHz.

**Root cause**: MT6795 I2C TIMING register stores (sample_cnt-1, step_cnt-1) packed.
- At 17.06 MHz bus (TIMERclk), value `0x012A` = s=2, step=43 → 99.2 kHz
- Value `0x051A` = s=6, step=27 → 52.7 kHz (too slow for Synaptics S3528)

**Fix** (`hal/i2c_hal.S`):
```
g_touch_timing:  .word 0x012A    // 100kHz (kernel-correct for Synaptics S3528)
```

**New kernshell image**:
- SHA256: `285624021572d7b06a1aa8f0435e410b969420464c90ffcd27db24cbd4957fc8`
- Available at: `build/boot-kshell.img` and `/sdcard/ainaos-stock/boot-kshell-TIMING-FIX.img`

**Still needed**: UART0 connection for bring-up observation.

---

## Verification Checklist

- [ ] Boot log matches exact strings (`AINAOS v0.1`, `AINA HARNESS READY`, etc.)
- [ ] Dashboard pixels match 1440x2560 with correct tile colors
- [ ] SIM1 slash shows orange color
- [ ] Signal bars are muted (not solid)
- [ ] Battery outline is muted (not solid)
- [ ] `make test` and `make PLATFORM=mt6795 test` pass
- [ ] `test_fb.sh` passes all #124 peeks
- [ ] `test_fault.sh` passes (P01 data abort)
- [ ] `test_flat.sh` passes (libaina self-checks)

**Note:** All verification can be done in QEMU without hardware access.