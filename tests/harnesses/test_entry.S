// tests/harnesses/test_entry.S — Verifies clean zero-#ifdef boot/entry.S ->
// kernel_boot_main() -> runtime diag flag -> screen_mgr init sequence (#351).

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:

.section .rodata
.balign 4
msg_pass: .asciz "ENTRY_TEST: PASS\r\n"
msg_fail: .asciz "ENTRY_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    mov x0, #0                       // dtb_pa (unused in headless test)
    ADR_ABS x1, stack_top            // stack_top
    mov w2, #1                       // diag_override = 1
    bl ainaos_entry

// Override weak hook called right after kernel_boot_main() returns.
.global entry_after_boot
.type entry_after_boot, @function
entry_after_boot:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // kernel_boot_main must have returned E_OK (0)
    cbnz w0, fail

    // Runtime diag override (w2=1) must be active
    bl diag_is_enabled
    cmp w0, #1
    b.ne fail

    // FP/NEON must be enabled (CPACR_EL1.FPEN bits 21:20 == 0b11)
    mrs x9, cpacr_el1
    lsr x9, x9, #20
    and x9, x9, #3
    cmp x9, #3
    b.ne fail

    // Board memmap must validate cleanly
    bl board_validate_memmap
    cbnz w0, fail

    ADR_ABS x0, msg_pass
    bl puts
    ldp x29, x30, [sp], #16
    ret

fail:
    ADR_ABS x0, msg_fail
    bl puts
    ldp x29, x30, [sp], #16
    ret

puts:
    ADR_ABS x9, PL011_BASE
1:
    ldrb w10, [x0], #1
    cbz w10, 2f
    str w10, [x9]
    b 1b
2:
    ret
