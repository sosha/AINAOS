# BLU Pure XL (MT6795) driver inventory

This inventory describes the code currently in AINAOS and the evidence
available for each device path. “Implemented” means a code path exists; it
does not imply that the path has been validated on the BLU. QEMU coverage is
listed separately from physical-device evidence.

## Boot and interactive baseline

| Function | Implementation | State and evidence | Next gap |
| --- | --- | --- | --- |
| Boot entry, MMU, vectors | `boot/`, `hal/mmu_hal.S`, `boot/vectors.S` | Implemented; QEMU and BLU boot logs are recorded in `docs/bringup/` | Repeat clean boot after each board-driver change |
| UART console | `hal/uart_hal.S`, MT6795 platform setup | RX/TX and IRQ path implemented; boot/shell use it on target | Longer stress run and error recovery |
| GIC and generic timer | `hal/gic_hal.S`, `hal/timer_hal.S` | Implemented; QEMU coverage exists | Keep IRQ IDs and timer assumptions board-sourced |
| Display | `platform/mt6795/fb_lk_reuse.S`, GUI bridge | Reuses LK-initialized framebuffer/overlay; BLU display has been brought up | Native panel/DSI initialization and measured tear-free refresh are not implemented |
| Backlight | `hal/pwm_hal.S` | PWM level control and QEMU tests exist | BLU brightness behavior and safe minimum/blanking need device validation |
| Touch | Synaptics DSX path in `hal/i2c_hal.S` | I2C2 probe/poll and touch routing implemented; physical touch verification is documented under #45/#137 | Debounce, sustained input and wake behavior |
| Matrix keypad / volume keys | `hal/kpd_hal.S` | Polling/event handling implemented; QEMU tests exist | Verify all physical keys and suspend wake |
| PMIC power key | `hal/pwrkey_hal.S`, PWRAP helpers | Key status, interrupt setup, short/long policy implemented | Validate edge cases and reboot/off behavior on target |

## Storage and power safety

| Function | Implementation | State and evidence | Next gap |
| --- | --- | --- | --- |
| eMMC/MSDC | `hal/mmc_hal.S` | PIO initialization, block I/O and tests exist; target-specific behavior has prior device bring-up evidence | DMA is not implemented; repeat throughput and concurrency checks on current image |
| GPT/partition discovery | `kernel/gpt.S` and MMC path | Implemented and exercised in QEMU | Validate against target partition table after a clean boot |
| Charger status | `hal/charger_hal.S`, `hal/i2c_hal.S` | bq24192 at I2C2 `0x6b`; mock tests cover status/fault decoding | Confirm decoded states against physical charger transitions |
| Battery voltage | MT6332 AUXADC through PWRAP in `hal/charger_hal.S` | Kernel-source-derived sequence and fake-register tests exist | Compare raw-derived mV with stock readings on the BLU |
| Battery percentage | `battery_pct()` in `hal/charger_hal.S` | Monotonic interpolation and QEMU cases exist | Calibrate the curve against stock/known voltage; do not use it as a calibrated gauge yet |
| Low-battery response | Shell `battery check` | Manual path powers off only when the reported level is <=5% and not charging | Automatic policy is intentionally not enabled until target voltage/status readings are validated |
| Suspend/resume | No complete implementation found | Not implemented | Requires coordinated display, input wake, timer, and CPU idle sequencing |

## Optional and deferred hardware

| Hardware | Known target information | Current state |
| --- | --- | --- |
| USB / charging detection | MT6795 MUSB and bq24192; USB BC1.2 code exists | USB probe/CDC/BC1.2 paths are partial; role switching and full lifecycle need target testing |
| Audio | AK4375 observed at I2C4 `0x10` in stock runtime | No complete AINAOS audio playback/capture driver |
| Wi-Fi / Bluetooth | MT6630 combo subsystem | No complete firmware/protocol/host-stack path; defer pending firmware and WMT/STP work |
| Camera | Main and secondary camera devices observed in stock artifacts | No complete ISP/CSI/sensor pipeline; defer |
| Fingerprint | fpc1020 observed in device inventory | No complete driver; defer |
| Sensors | Board-specific I2C devices described in hardware notes | No unified sensor driver; inventory/addresses require verification before probing |

## Implementation order

1. Protect the existing boot, framebuffer, touch, keypad, and PIO eMMC paths
   with regression tests and clean target logs.
2. Validate charger status and AUXADC voltage against stock readings on the
   BLU. Keep automatic low-battery shutdown disabled until that comparison is
   complete; a bad voltage estimate could trigger an unexpected power-off.
3. Add an automatic, rate-limited battery policy only after voltage and
   charging-state inputs are confirmed. Expose unavailable readings as
   unknown rather than substituting a guessed value.
4. Take native DSI, suspend/resume, and complex peripheral drivers as separate
   hardware-backed projects. Do not infer register values from device names.

The source notes and captured runtime data are in `docs/hardware/power.md`,
`docs/hardware/input.md`, `docs/hardware/mmc.md`,
`docs/hardware/lineage-kernel.md`, and `docs/hardware/stock-runtime/`.
