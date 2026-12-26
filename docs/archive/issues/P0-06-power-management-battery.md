# Issue: Power Management & Battery Subsystem

**Title:** Implement battery monitoring, charging, suspend/resume, and power policy  
**Priority:** P0 (Critical — mobile device, must manage power)  
**Labels:** `power`, `battery`, `pmic`, `p0`  
**Target Device:** BLU Pure XL (MT6795, 3500 mAh), then production device  
**Status:** Open  

## Problem

AINAOS has no power management. The PMIC wrapper (0x1000D000) and MT6397 are not driven. There is no battery monitoring, no charging status, no suspend/resume, and no power policy. `PLAN.md §5` lists power management as Phase 5 (weeks 14–18), but for a personal intelligence device this should be P0 — a phone that can't report battery or suspend is not usable.

## Why This Matters for AINAOS

AINAOS runs on a phone with a 3500 mAh battery. The LLM daemon runs in the background continuously. Without power management:
- The device drains battery quickly (CPU never idles, backlight always on)
- Users can't see battery percentage
- No charging indication
- No screen-off suspend — the assistant is always "on" but burns power

## Acceptance Criteria

- [ ] PMIC driver: read battery voltage, current, temperature via AUXADC (MT6397)
- [ ] Battery percentage estimation and reporting via sysfs-like interface
- [ ] Charging detection: USB charger connected/disconnected, charging vs. discharging
- [ ] Backlight control: PWM brightness levels, auto-dim, screen blank
- [ ] Suspend: CPU clock gating, display off, wake on touch/power key/timer
- [ ] Low-battery shutdown at configurable threshold (e.g., 5%)
- [ ] Power key handler: short press = screen off/on, long press = power off menu
- [ ] Battery status exposed to LLM daemon (so assistant can say "battery is low")

## Related Research

- `reference/os-design-research/Secondary Memory - GeeksforGeeks.html` (power-aware I/O)
- `reference/os-design-research/Operating system based Virtualization - GeeksforGeeks.html` (power states)

## Dependencies

- Depends on: P0-05 complete hardware drivers (PMIC, I2C, PWM, KEYPAD)
- Depends on: P0-02 preemptive scheduler (suspend/resume interacts with scheduler)
- Blocks: all-day device operation, Demo MVP polish

## Notes for Implementation

- MT6397 registers accessed via PMIC wrapper at 0x1000D000
- Battery charging is handled by stock preloader/LK initially; AINAOS takes over after boot
- No complex CPU frequency scaling initially — simple idle/suspend is sufficient
- Document all PMIC register values with source
