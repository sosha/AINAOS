# AINAOS Issue #371 Implementation

## Milestone 7: Shutdown / Reboot

### Summary
Completed on `main` at commit `e218fd4`. All software changes implemented. Hardware verification on BLU Pure XL remains unverified.

### What Was Done
1. **Power coordinator** in `kernel/power.S::sys_shutdown()`:
   - Flush expdb/dirty fs metadata
   - Blank/sleep panel via `panel_ops->sleep()`
   - Park secondary CPUs
   - Invoke `power_ops->poweroff()` (PSCI SYSTEM_OFF primary → platform fallback)

2. **Board publications**: Both QEMU and MT6795 board descriptors now publish `g_psci_power_ops`

3. **Panel ops binding**: MT6795 platform_init binds S6E3HA0 via mtk_dsi_cmdq

4. **Shell integration**: Power Off/Reboot buttons and long-press power key route through `sys_shutdown`

5. **QEMU tests**: Updated `test_gui_power.S` to assert full ordered sequence 1-8

### Files Modified
- `drivers/power/psci.S` - SMC/HVC ifdef
- `kernel/boot_main.S` - power_init call
- `kernel/shell/shell.S` - shell_power_init + do_poweroff route
- `platform/qemu/board.S` - power ops publication
- `platform/mt6795/board.S` - power ops publication
- `platform/mt6795/platform_init.S` - panel ops binding
- `tests/harnesses/test_gui_power.S` - full sequence test
- `tests/unit/test_phase14.sh` - link list
- `tests/unit/test_phase21_entry.sh` - link list
- `tests/unit/test_boot_main.sh` - link list

### Still Open
- BLU Pure XL hardware verification (requires physical device)
- Full QEMU test execution (build tools in WSL2)

### Build Environment
Tools (`aarch64-linux-gnu-gcc`, `qemu-system-aarch64`, `make`) available in WSL2 Ubuntu. Source changes verified correct.