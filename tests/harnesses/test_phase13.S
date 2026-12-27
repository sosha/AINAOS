// tests/harnesses/test_phase13.S — Verifies ainaui_stamp_layout & stoundi_smp_partition_rows.

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
out_x:     .zero 4
out_y:     .zero 4
out_start: .zero 4
out_end:   .zero 4

.section .rodata
.balign 4
msg_pass: .asciz "PHASE13_TEST: PASS\r\n"
msg_fail: .asciz "PHASE13_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. diag stamp layout on 1440x2560 panel
    mov w0, #0
    bl diag_init
    mov w0, #1440
    mov w1, #2560
    ADR_ABS x2, out_x
    ADR_ABS x3, out_y
    bl ainaui_stamp_layout
    mov w21, #1
    cbz x0, fail
    ADR_ABS x9, out_x
    ldr w10, [x9]
    cmp w10, #1440
    b.hs fail
    ADR_ABS x9, out_y
    ldr w10, [x9]
    cmp w10, #2500                   // 2560 - 36 - 24 = 2500
    b.ne fail

    // 2. SMP row partition: 10 rows across 4 workers -> [0,3), [3,6), [6,8), [8,10)
    mov w0, #10
    mov w1, #4
    mov w2, #0
    ADR_ABS x3, out_start
    ADR_ABS x4, out_end
    bl stoundi_smp_partition_rows
    mov w21, #2
    cbnz w0, fail
    ADR_ABS x9, out_start
    ldr w10, [x9]
    cbnz w10, fail
    ADR_ABS x9, out_end
    ldr w10, [x9]
    cmp w10, #3
    b.ne fail

    mov w0, #10
    mov w1, #4
    mov w2, #3                       // last worker: [8, 10)
    ADR_ABS x3, out_start
    ADR_ABS x4, out_end
    bl stoundi_smp_partition_rows
    mov w21, #3
    cbnz w0, fail
    ADR_ABS x9, out_start
    ldr w10, [x9]
    cmp w10, #8
    b.ne fail
    ADR_ABS x9, out_end
    ldr w10, [x9]
    cmp w10, #10
    b.ne fail

    // Invalid worker_id >= n_workers returns EINVAL
    mov w0, #10
    mov w1, #4
    mov w2, #4
    bl stoundi_smp_partition_rows
    mov w21, #4
    cmp w0, #EINVAL
    b.ne fail

    ADR_ABS x0, msg_pass
    bl put_str
halt:
    wfe
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl put_str
    LOAD32 x1, PL011_BASE
    add w21, w21, #'0'
    str w21, [x1]
    mov w2, #'\r'
    str w2, [x1]
    mov w2, #'\n'
    str w2, [x1]
    b halt

put_str:
    LOAD32 x1, PL011_BASE
1:
    ldrb w2, [x0], #1
    cbz w2, 2f
    str w2, [x1]
    b 1b
2:
    ret
