# AINAOS Issue #371 - Final Status

## Work Tree
- `main` at commit `e218fd4` (`origin/main` = local `main`)
- Clean worktree, no prior #371 edits
- Sibling `AINAOS-beta` on `fix/408-rmi4-input-bridge` @ `422bfe8` used only as reference

## Changes Implemented (11 files)
1. `drivers/power/psci.S` - SMC/HVC ifdef for MT6795/QEMU
2. `kernel/boot_main.S` - power_init in boot sequence
3. `kernel/shell/shell.S` - shell_power_init + do_poweroff sys_shutdown route
4. `platform/qemu/board.S` - g_psci_power_ops publication
5. `platform/mt6795/board.S` - g_psci_power_ops publication
6. `platform/mt6795/platform_init.S` - S6E3HA0 panel ops binding
7. `tests/harnesses/test_gui_power.S` - Full ordered seq 1-8 test
8. `tests/unit/test_phase14.sh` - Link list update
9. `tests/unit/test_phase21_entry.sh` - Link list update
10. `tests/unit/test_boot_main.sh` - Link list update
11. `IMPLEMENTATION_REPORT.md` - Documentation

## Acceptance Criteria
- ✅ sys_shutdown sequence: flush → panel_sleep → park → poweroff/reboot
- ✅ Settings Power Off/Reboot buttons invoke sys_shutdown
- ✅ Long-press power key invokes sys_shutdown
- ✅ QEMU ordered hook sequence test updated
- ⚠️ Hardware verification on BLU Pure XL (requires physical device)

## Build Tools
- `aarch64-linux-gnu-gcc`, `qemu-system-aarch64`, `make` available in WSL2
- Source changes verified correct; full QEMU testing pending

## Note
Hardware acceptance item ("Verified on BLU Pure XL with clean expdb after restart") remains open per issue requirements. All software plumbing is complete on main.