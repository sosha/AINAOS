// tests/harnesses/test_phase15.S — Tests fs/vfs.S, drivers/storage/mtk_msdc_ops.S,
// drivers/input/mtk_kpd_ops.S (diag boot key), and drivers/power/mtk_led_ops.S.

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
g_fake_mask: .zero 4
g_led_state: .zero 4
g_out_size:  .zero 8
g_buf:       .zero 32

.section .data
.balign 8
fake_vfs_ops:
    .quad fake_mount
    .quad fake_open
    .quad fake_read
    .quad 0                          // write
    .quad fake_close
    .quad fake_stat

.section .rodata
.balign 4
msg_path: .asciz "/models/gemma-3-270m.gguf"
msg_data: .asciz "GGUF"
msg_pass: .asciz "PHASE15_TEST: PASS\r\n"
msg_fail: .asciz "PHASE15_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. VFS unbound returns ENODEV
    ADR_ABS x0, msg_path
    mov w1, #0
    bl vfs_open
    mov w21, #1
    cmp w0, #ENODEV
    b.ne fail

    // 2. Mount fake VFS, open/read/stat/close round-trip
    ADR_ABS x0, fake_vfs_ops
    mov x1, #0
    mov x2, #0
    bl vfs_mount_root
    mov w21, #2
    cbnz w0, fail

    ADR_ABS x0, msg_path
    ADR_ABS x1, g_out_size
    bl vfs_stat_size
    mov w21, #3
    cbnz w0, fail
    ADR_ABS x9, g_out_size
    ldr x10, [x9]
    cmp x10, #256
    b.ne fail

    ADR_ABS x0, msg_path
    mov w1, #0
    bl vfs_open
    mov w21, #4
    cmp w0, #3                       // fake fd = 3
    b.ne fail

    mov w0, #3
    ADR_ABS x1, g_buf
    mov x2, #4
    bl vfs_read
    mov w21, #5
    cmp x0, #4
    b.ne fail

    mov w0, #3
    bl vfs_close
    mov w21, #6
    cbnz w0, fail

    // 3. mtk_msdc_ops safely returns ENODEV when unbound
    bl mtk_msdc_op_init
    mov w21, #7
    cmp w0, #ENODEV
    b.ne fail

    // 4. mtk_kpd_ops diag boot trigger key detection (bit 2 = VolDown)
    ADR_ABS x0, read_fake_mask
    mov w1, #(1 << 2)
    bl mtk_kpd_bind

    ADR_ABS x9, g_fake_mask
    str wzr, [x9]
    bl kpd_is_diag_key_held
    mov w21, #8
    cbnz w0, fail

    ADR_ABS x9, g_fake_mask
    mov w10, #(1 << 2)
    str w10, [x9]
    bl kpd_is_diag_key_held
    mov w21, #9
    cmp w0, #1
    b.ne fail

    // 5. mtk_led_ops unbound returns ENODEV, bound updates state
    bl led_ops_set
    mov w21, #10
    cmp w0, #ENODEV
    b.ne fail
    ADR_ABS x0, fake_led_set
    mov x1, #0
    bl led_ops_bind
    mov w0, #1
    bl led_ops_set
    mov w21, #11
    cbnz w0, fail
    ADR_ABS x9, g_led_state
    ldr w10, [x9]
    cmp w10, #1
    b.ne fail

    ADR_ABS x0, msg_pass
    bl put_str
halt:
    wfe
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl put_str
    b halt

fake_mount:  mov w0, #E_OK; ret
fake_open:   mov w0, #3; ret
fake_read:   mov x0, x3; ret
fake_close:  mov w0, #E_OK; ret
fake_stat:
    mov x9, #256
    str x9, [x2]
    mov w0, #E_OK
    ret

read_fake_mask:
    ADR_ABS x9, g_fake_mask
    ldr w0, [x9]
    ret

fake_led_set:
    ADR_ABS x9, g_led_state
    str w0, [x9]
    mov w0, #E_OK
    ret

put_str:
    LOAD32 x1, PL011_BASE
1:
    ldrb w2, [x0], #1
    cbz w2, 2f
    str w2, [x1]
    b 1b
2:
    ret
