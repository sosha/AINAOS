// tests/harnesses/test_boot_main.S — Boots the portable kernel_boot_main()
// end-to-end on QEMU using ONLY g_board_desc + *_ops vtables (zero PLATFORM_*
// #ifdefs, zero selftest #ifdefs in runtime code!).

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/board_desc.inc"
.include "include/ops.inc"

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
ram_disk:
    .zero 1024                       // 2 sectors
sec_out:
    .zero 512

.section .rodata
.balign 4
msg_pass: .asciz "BOOT_MAIN_TEST: PASS\r\n"
msg_fail: .asciz "BOOT_MAIN_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // Bind platform bases into portable ops drivers
    ADR_ABS x19, g_board_desc
    ldr x0, [x19, #BD_OFF_GICD_BASE_U64]
    ldr x1, [x19, #BD_OFF_GICC_BASE_U64]
    bl gicv2_bind_bases

    LOAD32 x0, 0x09000000            // QEMU PL011 MMIO base
    bl pl011_bind_base

    ADR_ABS x0, ram_disk
    mov x1, #1024
    bl ramblk_bind

    // Wire *_ops pointers into g_board_desc
    ADR_ABS x9, g_pl011_uart_ops
    str x9, [x19, #BD_OFF_UART_OPS_U64]
    ADR_ABS x9, g_gicv2_irq_ops
    str x9, [x19, #BD_OFF_IRQ_OPS_U64]
    ADR_ABS x9, g_arm_arch_timer_ops
    str x9, [x19, #BD_OFF_TIMER_OPS_U64]
    ADR_ABS x9, g_input_fake_touch_ops
    str x9, [x19, #BD_OFF_TOUCH_OPS_U64]
    ADR_ABS x9, g_panel_null_ops
    str x9, [x19, #BD_OFF_PANEL_OPS_U64]
    ADR_ABS x9, g_ram_block_ops
    str x9, [x19, #BD_OFF_BLOCK_OPS_U64]

    // Call portable kernel_boot_main(g_board_desc, diag_override=0)
    mov x0, x19
    mov w1, #0
    bl kernel_boot_main
    cbnz w0, fail

    // Verify ram_block_ops read/write round-trip
    ADR_ABS x2, ram_disk
    LOAD32 w3, 0xCAFEBABE
    str w3, [x2, #512]               // sector 1 byte 0
    mov x0, #1                       // lba 1
    mov x1, #1                       // 1 sector
    ADR_ABS x2, sec_out
    bl ramblk_read
    cbnz w0, fail
    ADR_ABS x2, sec_out
    ldr w4, [x2]
    LOAD32 w3, 0xCAFEBABE
    cmp w4, w3
    b.ne fail

    // Print stamp & PASS through portable pl011_putc
    bl diag_stamp_str
    bl put_str_ops
    mov w0, #'\r'
    bl pl011_putc
    mov w0, #'\n'
    bl pl011_putc
    ADR_ABS x0, msg_pass
    bl put_str_ops
halt:
    wfe
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl put_str_ops
    b halt

put_str_ops:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
1:
    ldrb w0, [x19], #1
    cbz w0, 2f
    bl pl011_putc
    b 1b
2:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
