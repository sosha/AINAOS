// boot/entry.S — Clean, portable, zero-#ifdef AArch64 entry sequence (#351).
//
// Designed to replace the 1,748-line #ifdef-laden boot/start.S once hardware
// cutover completes. Exports ainaos_entry() so it coexists cleanly with
// legacy boot/start.S during the transition.
//
// Sequence:
//   1. Save incoming DTB pointer (x0) in callee-saved x20.
//   2. Drop EL2 -> EL1h if entered at EL2 (no-op if already at EL1).
//   3. Enable FP/NEON (CPACR_EL1.FPEN = 0b11) for lib/ggml_neon/.
//   4. Zero .bss between __bss_start and __bss_end.
//   5. Call kernel_boot_main(&g_board_desc, diag_override=0).
//   6. Pass boot status (w0) to board_boot_complete(w0) if weak symbol overridden,
//      then park in wfe loop.

.include "include/asm_macros.inc"
.include "include/board_desc.inc"

.section .text

// ainaos_entry(x0 = dtb_pa, x1 = stack_top, w2 = diag_override_flag)
// Drops EL2 -> EL1h, enables FP/NEON, zeroes .bss, runs kernel_boot_main().
FUNC_BEGIN ainaos_entry
    mov x20, x0                      // preserve DTB pointer
    mov x21, x1                      // preserve caller stack top
    mov w22, w2                      // preserve runtime diag override

    mrs x9, CurrentEL
    lsr x9, x9, #2
    and x9, x9, #3
    cmp x9, #2
    b.ne 1f

    // EL2 -> EL1h pass-through (AArch64 EL1, timers & FP/SIMD untrapped)
    movz x9, #0x8000, lsl #16        // HCR_EL2.RW = 1
    msr hcr_el2, x9
    mov x9, #3                       // CNTHCTL_EL2.EL1PCTEN | EL1PCEN
    msr cnthctl_el2, x9
    msr cntvoff_el2, xzr
    msr cptr_el2, xzr
    msr hstr_el2, xzr
    isb
    adr x9, 1f
    msr elr_el2, x9
    mov x9, #0x3C5                   // EL1h, DAIF masked
    msr spsr_el2, x9
    eret

1:
    // Set stack pointer
    cbz x21, 2f
    mov sp, x21
2:
    // Enable FP/NEON at EL1/EL0 (CPACR_EL1.FPEN = 0b11, bits 21:20)
    mrs x9, cpacr_el1
    orr x9, x9, #(3 << 20)
    msr cpacr_el1, x9
    isb

    // Zero .bss using 8-byte aligned stores (SCTLR_EL1.A safe)
    ADR_ABS x9, __bss_start
    ADR_ABS x10, __bss_end
3:
    cmp x9, x10
    b.hs 4f
    str xzr, [x9], #8
    b 3b
4:
    // Run linear portable kernel initialization
    ADR_ABS x0, g_board_desc
    mov w1, w22
    bl kernel_boot_main

    // Optional post-boot hook (weak default returns cleanly)
    bl entry_after_boot

5:
    wfe
    b 5b
FUNC_END ainaos_entry

.weak entry_after_boot
.type entry_after_boot, @function
entry_after_boot:
    ret
.size entry_after_boot, . - entry_after_boot
