# Issue: Complete All Target Hardware Drivers

**Title:** Implement drivers for ALL hardware on BLU Pure XL and production device  
**Priority:** P0 (Critical — "activate and use all hardware in target device")  
**Labels:** `drivers`, `hardware`, `p0`, `device-specific`  
**Target Device:** BLU Pure XL (MT6795), then production device  
**Status:** Open  

## Problem

AINAOS is missing drivers for most hardware on the BLU Pure XL. Per `PLAN.md §3.2`, Camera (24 MP/8 MP), Fingerprint (fpc1020), WiFi (MT6630), Audio (AK4375), Sensors, and Modem/Phone (CCCI) are all deferred to post-demo. `drivers/` directory contains only `.gitkeep`. Real hardware support lives in stubs in `hal/` with test-only fakes.

Hardware inventory from `README.md` and `PLAN.md §2.5`:
| Hardware | Base Address | Status |
|---|---|---|
| UART0/1/2/3 | 0x11002000-0x11005000 | Partial (UART0 probed) |
| GIC-400 | 0x10221000/0x10222000 | Implemented |
| Generic Timer | PPI 30 | Implemented |
| MSDC0 eMMC | 0x11230000 | Partial (PIO only, no DMA) |
| I2C0-4 | 0x11007000-0x11011000 | Missing |
| DISP / MMSYS | 0x14000000+ | Partial (OVL0 reuse only) |
| DSI0 | 0x1401B000 | Partial (trigger only) |
| MIPI_TX0 | 0x10215000 | Missing |
| PMIC wrapper | 0x1000D000 | Missing |
| TOPRGU watchdog | 0x10007000 | Partial (disable only) |
| APXGPT / CPUXGPT | 0x10008000 / 0x10002000 | Missing |
| USB0 MUSB | 0x11200000 | Partial (PHY stub) |
| AUDIO | 0x11220000 | Missing |
| KEYPAD | 0x10010000 | Missing |
| DISP_PWM0 backlight | 0x1401E000 | Missing |
| EINT touch (EINT 6) | 0x1000B000 | Missing |

Missing entirely: Camera ISP/CSI, Fingerprint fpc1020, WiFi MT6630, Modem CCCI, AK4375 codec, all sensors (accel, gyro, proximity, compass), touch controller.

## Why This Matters for AINAOS

The user requirement: *"It should be able to activate and use all the hardware in the target device."* A personal intelligence device needs:
- Touch screen for primary input
- Camera for visual input / assistant features
- Microphone + audio for voice assistant
- WiFi for cloud fallback / updates (even if inference is local)
- Modem for calls/SMS (personal assistant integrates with phone data)
- Sensors for context awareness (proximity, accelerometer)
- Battery/PMIC for power management (mobile device)

## Acceptance Criteria

### P0a — Display & Input (blocks Demo MVP)
- [ ] Touch controller driver (I2C, likely GT9xx or FT5x06, EINT 6)
- [ ] Backlight PWM control (DISP_PWM0 0x1401E000)
- [ ] Full DSI panel init for `gn_smd_s6e3ha0_wqhd` (not just LK reuse fallback)
- [ ] KEYPAD driver (power, volume buttons)

### P0b — Core Device Hardware (blocks production)
- [ ] PMIC driver (MT6397 via wrapper 0x1000D000): battery voltage, charging status
- [ ] Audio driver (AK4375 on I2C4 0x10, AUDIO 0x11220000): speaker, microphone, headphone
- [ ] WiFi driver (MT6630 via SDIO): scan, join, DHCP
- [ ] Camera driver (24 MP main + 8 MP secondary via MIPI CSI + ISP)
- [ ] Fingerprint driver (fpc1020)
- [ ] Modem/CCCI driver: AT commands, SMS, call status
- [ ] Sensors: accelerometer, gyro, proximity, compass (I2C)

### P0c — Power Management
- [ ] Battery monitoring and percentage reporting
- [ ] Charging detection and USB power role
- [ ] Suspend/resume (screen off, CPU idle)
- [ ] Low-battery shutdown

## Related Research

- `reference/os-design-research/Secondary Memory - GeeksforGeeks.html` (eMMC)
- `reference/os-design-research/Device drivers` concepts (implicit in OS research)

## Dependencies

- Depends on: P0-04 synchronization primitives (driver register access must be thread-safe)
- Depends on: P0-01 buddy allocator (driver buffers)
- Blocks: Demo MVP completion, personal assistant features (voice, camera, SMS)

## Notes for Implementation

- Each driver in `drivers/<name>.S` with a HAL wrapper in `hal/<name>_hal.S`
- Every MMIO address must be documented with source (DTB, disassembly, datasheet)
- Use `peek32`/guarded access for probing unknown registers
- Drivers must be interrupt-driven where possible, not polled
- Camera and modem are complex — stub them early, flesh out post-demo
