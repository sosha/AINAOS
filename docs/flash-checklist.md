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

1. **Reboot to stock Android** via fastboot:
   ```bash
   fastboot reboot
   ```
2. **Verify stock state**:
   - `su -c id` → `uid=100 (system)` (not root)
   - `cat /proc/partitions` shows original partitions
   - `dmesg` contains `Stock Android` messages

3. **Restore second backup** (if needed):
   ```bash
   fastboot flash nvram %USERPROFILE%\AINAOS-nvram-second-copy\nvram.img
   fastboot reboot
   ```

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