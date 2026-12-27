// tests/harnesses/test_phase11.S — Verifies sched_yield_safe (clears DAIF.I),
// ainaui_label_center_x / truncate_ascii, and tok_vocab_encode longest-match.

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
txt_out:    .zero 64
tok_ids:    .zero 64
g_daif_seen:.zero 8

.section .data
.balign 8
vocab_tbl:
    .quad tok_he
    .word 2, 100
    .quad tok_hello
    .word 5, 200
    .quad tok_world
    .word 5, 300

.section .rodata
.balign 4
tok_he:    .asciz "he"
tok_hello: .asciz "hello"
tok_world: .asciz "world"
src_long:  .asciz "hello Stoundi"
exp_trunc: .asciz "hello S..."
src_tok:   .asciz "hello!"
msg_pass:  .asciz "PHASE11_TEST: PASS\r\n"
msg_fail:  .asciz "PHASE11_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. sched_yield_safe MUST clear DAIF.I even if caller masked IRQs
    msr daifset, #2                  // mask I bit (like exception entry does!)
    ADR_ABS x0, fake_yield
    bl sched_bind_yield
    bl sched_yield_safe
    mov w21, #1
    cbnz w0, fail
    ADR_ABS x9, g_daif_seen
    ldr x10, [x9]
    tst x10, #(1 << 7)               // DAIF.I bit must be 0!
    b.ne fail

    // 2. label center & truncate
    mov w0, #10
    mov w1, #100
    mov w2, #40
    bl ainaui_label_center_x
    mov w21, #2
    cmp w0, #40                      // 10 + (100 - 40) / 2 = 40
    b.ne fail

    ADR_ABS x0, src_long
    ADR_ABS x1, txt_out
    mov w2, #10
    mov w3, #64
    bl ainaui_label_truncate_ascii
    ADR_ABS x0, txt_out
    ADR_ABS x1, exp_trunc
    bl lib_str_eq
    mov w21, #3
    cmp w0, #1
    b.ne fail

    // 3. tok_vocab_encode("hello!") -> [200 ("hello", longest match!), 1000+'!']
    ADR_ABS x0, vocab_tbl
    mov w1, #3
    ADR_ABS x2, src_tok
    mov w3, #6
    ADR_ABS x4, tok_ids
    mov w5, #8
    mov w6, #1000                    // byte fallback base
    bl tok_vocab_encode
    mov w21, #4
    cmp x0, #2
    b.ne fail
    ADR_ABS x9, tok_ids
    ldr w10, [x9, #0]
    cmp w10, #200
    b.ne fail
    ldr w10, [x9, #4]
    cmp w10, #1033                   // 1000 + '!' (33)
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

fake_yield:
    mrs x10, daif
    ADR_ABS x9, g_daif_seen
    str x10, [x9]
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
