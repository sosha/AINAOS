# Porting AINAOS (`beta`) to a Production Device

The `beta` architecture isolates every board- and SoC-specific detail behind
`platform/<board>/` and `drivers/` `*_ops` vtables. Bringing up a new production
device should require **zero edits** to `include/`, `lib/`, `kernel/`, `fs/`, or
`gui/`.

## Step-by-Step Checklist

1. **Create `platform/<board>/memmap.inc`:**
   - Define `BOARD_RAM_BASE_PA`, `BOARD_RAM_SIZE`, `BOARD_KERNEL_LOAD_PA`,
     `BOARD_SHM_PA`/`SIZE`, `BOARD_BACKBUF_PA`/`SIZE`, `BOARD_BUDDY_BASE_PA`/`SIZE`,
     and `BOARD_MODEL_ARENA_PA`/`SIZE`.
   - Keep physical bases (`_PA`) strictly separate from virtual aliases (`_VA_ALIAS`).
2. **Create `platform/<board>/board.S`:**
   - Publish `g_board_desc` matching [board_desc.inc](../include/board_desc.inc).
   - Implement `board_validate_memmap()` verifying non-overlapping windows.
   - Make **zero** upward calls into `gui/` or `kernel/`.
3. **Bind `*_ops` drivers** ([ops.inc](../include/ops.inc)):
   - Reuse directly: `drivers/timer/arm_arch_timer.S`, `drivers/irq/gicv2.S`,
     `drivers/input/rmi4_touch.S` (if Synaptics), `drivers/display/panel_s6e3ha0.S`
     (if S6E3HA0 AMOLED) or `panel_pwm.S` (if PWM LCD), `drivers/power/psci.S`.
   - Add new drivers only for hardware blocks unique to the new SoC
     (`uart_ops`, `i2c_ops`, `block_ops`, `fb_ops`, DSI host `send_fn`, `power_ops` fallback).
4. **Add `Stoundi` acceleration (optional):**
   - Register ARMv8.2-A `SDOT` / `I8MM` / `SME` dot-product kernels inside
     `lib/ggml_neon/` dispatch — zero changes to `lib/gguf/`, `lib/tokenizer/`,
     `lib/llm_arch/`, or `stoundi_daemon`.
5. **Verify architectural gates in CI:**
   - `python3 tools/check_bss_align.py build/ainaos.<board>.elf`
   - `python3 tools/check_deps.py`
   - `python3 tools/check_no_platform_leaks.py`
   - `make PLATFORM=<board> DIAG=0 build` and `DIAG=1 build` (same runtime init graph).
   - Run standalone harnesses (`test_lib.sh`, `test_gguf_board.sh`, `test_phase3_core.sh`,
     `test_ggml_full.sh`, `test_gui_power.sh`).

## Safety Reminder

Always verify partition boundaries, bootloader handoff contracts, and
off-device backups before flashing any physical hardware (see [safety.md](safety.md)).
