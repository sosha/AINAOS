// kernel/boot_main.S — Clean, linear, portable kernel initialization sequence.
// Replaces the 1,748-line #ifdef-laden boot/start.S orchestration (Phase 3).
// Zero PLATFORM_* or *_SELFTEST #ifdefs! All board specifics come from g_board_desc.

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/board_desc.inc"
.include "include/ops.inc"

.section .text

// kernel_boot_main(x0 = const struct board_desc *bd, w1 = diag_override_flag) -> w0 = E_OK / -errno
// Deterministic init order:
//   1. Validate board memory map (non-overlapping windows)
//   2. Initialize runtime diag flag (single binary, build default OR boot key)
//   3. Initialize UART ops (if present)
//   4. Initialize GICv2 irq ops (if present)
//   5. Initialize timer ops (if present)
//   6. Initialize SPSC input_core queue
//   7. Initialize touch ops (if present)
//   8. Initialize panel ops (if present)
//   9. Initialize block ops (if present)
//  10. Initialize āinaUI screen_mgr
FUNC_BEGIN kernel_boot_main
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // bd
    mov w20, w1                      // diag_override

    cbz x19, kbm_einval

    // 1. Validate memory windows
    bl board_validate_memmap
    cbnz w0, kbm_ret

    // 2. Runtime diag flag (same binary for demo & diag)
    mov w0, w20
    bl diag_init

    // 3. UART ops
    ldr x9, [x19, #BD_OFF_UART_OPS_U64]
    cbz x9, 1f
    ldr x10, [x9, #UART_OPS_INIT]
    cbz x10, 1f
    blr x10
1:
    // 4. IRQ ops
    ldr x9, [x19, #BD_OFF_IRQ_OPS_U64]
    cbz x9, 2f
    ldr x10, [x9, #IRQ_OPS_INIT]
    cbz x10, 2f
    blr x10
2:
    // 5. Timer ops
    ldr x9, [x19, #BD_OFF_TIMER_OPS_U64]
    cbz x9, 3f
    ldr x10, [x9, #TIMER_OPS_INIT]
    cbz x10, 3f
    blr x10
3:
    // 6. SPSC input core
    bl input_core_init
    cbnz w0, kbm_ret

    // 7. Touch ops
    ldr x9, [x19, #BD_OFF_TOUCH_OPS_U64]
    cbz x9, 4f
    ldr x10, [x9, #TOUCH_OPS_INIT]
    cbz x10, 4f
    blr x10
4:
    // 8. Panel ops
    ldr x9, [x19, #BD_OFF_PANEL_OPS_U64]
    cbz x9, 5f
    ldr x10, [x9, #PANEL_OPS_INIT]
    cbz x10, 5f
    blr x10
5:
    // 9. Block ops
    ldr x9, [x19, #BD_OFF_BLOCK_OPS_U64]
    cbz x9, 6f
    ldr x10, [x9, #BLOCK_OPS_INIT]
    cbz x10, 6f
    blr x10
6:
    // Shutdown coordinator uses the same board-published panel and power
    // backends. Flush/CPU-parking hooks are supplied by the platform runtime.
    mov x0, xzr
    ldr x1, [x19, #BD_OFF_PANEL_OPS_U64]
    mov x2, xzr
    ldr x3, [x19, #BD_OFF_POWER_OPS_U64]
    bl power_init

    // 10. ainaUI screen manager
    bl ainaui_screen_mgr_init

    mov w0, #E_OK
    b kbm_ret

kbm_einval:
    mov w0, #EINVAL
kbm_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END kernel_boot_main
