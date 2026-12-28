// tests/harnesses/test_phase19.S — Verifies MT6795 RTC BBPU power-off fallback
// sequence (#371) and runtime diag-gated debug CLI dispatcher (#354).

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
g_wr_count:    .zero 4
g_last_reg:    .zero 4
g_last_val:    .zero 4
g_prot_seen1:  .zero 4
g_prot_seen2:  .zero 4
g_f32kob_seen: .zero 4
g_bbpu_seen:   .zero 4
g_handler_hit: .zero 4

.section .rodata
.balign 4
msg_cmd:  .asciz "llm bench"
msg_pass: .asciz "PHASE19_TEST: PASS\r\n"
msg_fail: .asciz "PHASE19_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. Unbound RTC BBPU returns ENODEV
    bl mtk_rtc_bbpu_poweroff
    cmp w0, #ENODEV
    b.ne fail

    // 2. Bind fake PMIC read/write and verify full BBPU power-down sequence
    ADR_ABS x0, fake_pmic_rd16
    ADR_ABS x1, fake_pmic_wr16
    bl mtk_rtc_bbpu_bind
    bl mtk_rtc_bbpu_poweroff
    cbnz w0, fail

    ADR_ABS x9, g_prot_seen1
    ldr w10, [x9]
    cmp w10, #1
    b.ne fail
    ADR_ABS x9, g_prot_seen2
    ldr w10, [x9]
    cmp w10, #1
    b.ne fail
    ADR_ABS x9, g_f32kob_seen
    ldr w10, [x9]
    cmp w10, #1
    b.ne fail
    ADR_ABS x9, g_bbpu_seen
    ldr w10, [x9]
    cmp w10, #1
    b.ne fail

    // 3. Debug CLI denied in demo mode (diag=0)
    ADR_ABS x0, fake_cli_handler
    bl debug_cli_init
    mov w0, #0
    bl diag_init
    ADR_ABS x0, msg_cmd
    bl debug_cli_exec
    cmp w0, #EPERM
    b.ne fail
    bl debug_cli_denied_count
    cmp w0, #1
    b.ne fail
    bl debug_cli_exec_count
    cbnz w0, fail

    // 4. Debug CLI executes when runtime diag=1
    mov w0, #1
    bl diag_init
    ADR_ABS x0, msg_cmd
    bl debug_cli_exec
    cmp w0, #42
    b.ne fail
    bl debug_cli_exec_count
    cmp w0, #1
    b.ne fail
    ADR_ABS x9, g_handler_hit
    ldr w10, [x9]
    cmp w10, #1
    b.ne fail

    ADR_ABS x0, msg_pass
    bl puts
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl puts
halt:
    wfe
    b halt

fake_pmic_rd16:
    // RTC_BBPU (0x8000): CBUSY clear (0)
    // RTC_PDN1 (0x802C): no GPIO users (0)
    // RTC_CON  (0x803E): 0x0001
    movz w9, #0x803E
    cmp w0, w9
    b.eq 1f
    mov w0, #0
    ret
1:
    mov w0, #1
    ret

fake_pmic_wr16:
    ADR_ABS x9, g_wr_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]

    movz w9, #0x8036
    cmp w0, w9
    b.ne 1f
    movz w9, #0x586A
    cmp w1, w9
    b.ne 11f
    ADR_ABS x9, g_prot_seen1
    mov w10, #1
    str w10, [x9]
    ret
11:
    movz w9, #0x9136
    cmp w1, w9
    b.ne 9f
    ADR_ABS x9, g_prot_seen2
    mov w10, #1
    str w10, [x9]
    ret
1:
    movz w9, #0x803E
    cmp w0, w9
    b.ne 2f
    cmp w1, #0x0021                  // 0x0001 | F32KOB (0x20)
    b.ne 9f
    ADR_ABS x9, g_f32kob_seen
    mov w10, #1
    str w10, [x9]
    ret
2:
    movz w9, #0x8000
    cmp w0, w9
    b.ne 9f
    movz w9, #0x4309
    cmp w1, w9
    b.ne 9f
    ADR_ABS x9, g_bbpu_seen
    mov w10, #1
    str w10, [x9]
9:
    ret

fake_cli_handler:
    ADR_ABS x9, g_handler_hit
    mov w10, #1
    str w10, [x9]
    mov w0, #42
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
