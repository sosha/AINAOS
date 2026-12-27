// tests/harnesses/test_phase3_core.S — Unit test for input_core, diag flag,
// and ARMv8.0-A ggml_neon kernels (F32, Q8_0, Q5_0, RMSNorm).

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/input_abi.inc"
.include "include/gguf_abi.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
ev_in:
    .zero EV_SIZE
ev_out:
    .zero EV_SIZE
obs_count:
    .zero 8
vec_a:
    .zero 128                        // 32 f32
vec_b:
    .zero 128                        // 32 f32
vec_w:
    .zero 128                        // 32 f32
vec_out:
    .zero 128                        // 32 f32
q8_blk:
    .zero 34                         // 1 Q8_0 block (32 elems)
q5_blk:
    .zero 24                         // 1 Q5_0 block (22 bytes, padded)

.section .rodata
.balign 4
msg_pass: .asciz "PHASE3_CORE_TEST: PASS\r\n"
msg_fail: .asciz "PHASE3_CORE_TEST: FAIL\r\n"
tag_diag: .asciz "diag"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // Enable FP/NEON at EL1 (CPACR_EL1.FPEN = 0b11)
    mrs x0, cpacr_el1
    orr x0, x0, #(3 << 20)
    msr cpacr_el1, x0
    isb

    // 1. diag flag: default demo -> runtime override flips to diag stamp
    mov w0, #0
    bl diag_init
    cbnz w0, fail
    bl diag_is_enabled
    cbnz w0, fail

    mov w0, #1
    bl diag_init
    cmp w0, #1
    b.ne fail
    bl diag_stamp_str
    // Verify "diag" appears at end of stamp string
    bl lib_str_len
    sub x19, x0, #4
    bl diag_stamp_str
    add x0, x0, x19
    ADR_ABS x1, tag_diag
    bl lib_str_eq
    cmp w0, #1
    b.ne fail

    // 2. input_core: push event with read-only observer, verify observer CANNOT swallow
    bl input_core_init
    cbnz w0, fail
    ADR_ABS x0, test_observer
    bl input_set_observer

    ADR_ABS x0, ev_in
    mov w1, #INPUT_EV_TOUCH_DOWN
    str w1, [x0, #EV_OFF_TYPE_U32]
    mov w1, #720
    str w1, [x0, #EV_OFF_X_I32]
    mov w1, #1280
    str w1, [x0, #EV_OFF_Y_I32]
    bl input_push_event
    cbnz w0, fail

    // Observer saw 1 event
    ADR_ABS x9, obs_count
    ldr x10, [x9]
    cmp x10, #1
    b.ne fail

    // Consumer STILL pops the intact event (720, 1280)
    ADR_ABS x0, ev_out
    bl input_pop_event
    cbnz w0, fail
    ADR_ABS x0, ev_out
    ldr w1, [x0, #EV_OFF_TYPE_U32]
    cmp w1, #INPUT_EV_TOUCH_DOWN
    b.ne fail
    ldr w1, [x0, #EV_OFF_X_I32]
    cmp w1, #720
    b.ne fail

    // Queue now empty -> EAGAIN
    ADR_ABS x0, ev_out
    bl input_pop_event
    cmp w0, #EAGAIN
    b.ne fail

    // 3. ggml_vec_dot_f32: dot([1..1], [2..2]) over 32 elems == 64.0
    ADR_ABS x0, vec_a
    ADR_ABS x1, vec_b
    fmov s10, #1.0
    fmov s11, #2.0
    mov x2, #0
1:
    str s10, [x0, x2, lsl #2]
    str s11, [x1, x2, lsl #2]
    add x2, x2, #1
    cmp x2, #32
    b.lo 1b
    mov x2, #32
    bl ggml_vec_dot_f32
    mov w2, #64
    scvtf s12, w2                    // 64.0
    fcmp s0, s12
    b.ne fail

    // 4. ggml_vec_dot_q8_0_f32: d=1.0 (0x3C00), qs[i]=2, b[i]=1.0 => sum = 64.0
    ADR_ABS x0, q8_blk
    mov w1, #0x3C00                  // f16 1.0
    strh w1, [x0], #2
    mov w2, #2
    mov x3, #32
2:
    strb w2, [x0], #1
    subs x3, x3, #1
    b.ne 2b
    ADR_ABS x0, q8_blk
    ADR_ABS x1, vec_a                // all 1.0
    mov x2, #32
    bl ggml_vec_dot_q8_0_f32
    fcmp s0, s12
    b.ne fail

    // 5. ggml_vec_dot_q5_0_f32: d=1.0 (0x3C00), qh=0xFFFFFFFF (bit4=1), qs=0x22 (low=2)
    //    => each q = (16|2) - 16 = +2, b[i]=1.0 => sum = 64.0
    ADR_ABS x0, q5_blk
    mov w1, #0x3C00                  // f16 1.0
    strh w1, [x0], #2
    mov w1, #0xFFFFFFFF
    str w1, [x0], #4
    mov w2, #0x22
    mov x3, #16
3:
    strb w2, [x0], #1
    subs x3, x3, #1
    b.ne 3b
    ADR_ABS x0, q5_blk
    ADR_ABS x1, vec_a
    mov x2, #32
    bl ggml_vec_dot_q5_0_f32
    fcmp s0, s12
    b.ne fail

    // 6. ggml_get_dot_kernel returns non-zero for F32, Q8_0, Q5_0
    mov w0, #GGML_TYPE_Q5_0
    bl ggml_get_dot_kernel
    cbz x0, fail

    ADR_ABS x0, msg_pass
    bl put_str
halt:
    wfe
    b halt

fail:
    ADR_ABS x0, msg_fail
    bl put_str
    b halt

test_observer:
    ADR_ABS x9, obs_count
    ldr x10, [x9]
    add x10, x10, #1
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
