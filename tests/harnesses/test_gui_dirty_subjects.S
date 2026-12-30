// tests/harnesses/test_gui_dirty_subjects.S — Verifies dirty-rect tracking (#401),
// partial backbuffer blit, and reactive Subjects (#402).

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/fb_abi.inc"

.equ PL011_BASE, 0x09000000
.equ TEST_W,     16
.equ TEST_H,     16
.equ TEST_STR,   (TEST_W * 4)

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
.balign 8
g_rect_out:
    .zero 16
g_obs_count:
    .zero 4
g_obs_last_id:
    .zero 4
g_obs_last_val:
    .zero 8
.balign 16
g_src_fb_buf:
    .zero (TEST_W * TEST_H * 4)
.balign 16
g_dst_fb_buf:
    .zero (TEST_W * TEST_H * 4)

.section .data
.balign 8
g_src_fb:
    .quad g_src_fb_buf
    .word TEST_W
    .word TEST_H
    .word TEST_STR
    .word 1
.balign 8
g_dst_fb:
    .quad g_dst_fb_buf
    .word TEST_W
    .word TEST_H
    .word TEST_STR
    .word 1
.balign 4
g_subj_rect:
    .word 4, 5, 6, 3                 // x=4, y=5, w=6, h=3
.balign 8
g_subj_bright:
    .word 1                          // id = 1
    .word 0                          // type = u32
    .quad 128                        // initial value
    .word 0                          // version
    .word 0                          // flags
    .quad obs_cb                     // observer callback
    .quad g_subj_rect                // bound dirty rect
.balign 8
g_subj_reply:
    .word 2                          // id = 2
    .word 1                          // type = ptr
    .quad 0                          // initial ptr
    .word 0                          // version
    .word 0                          // flags
    .quad 0                          // no observer
    .quad 0                          // no rect

.section .rodata
.balign 4
msg_hello: .asciz "hello"
msg_pass:  .asciz "DIRTY_SUBJ_TEST: PASS\r\n"
msg_fail:  .asciz "DIRTY_SUBJ_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // 1. Dirty reset -> clean
    mov w0, #TEST_W
    mov w1, #TEST_H
    bl ainaui_dirty_reset
    ADR_ABS x0, g_rect_out
    bl ainaui_dirty_get
    cbnz w0, fail

    // 2. Non-positive rect ignored
    mov w0, #2
    mov w1, #2
    mov w2, #0
    mov w3, #5
    bl ainaui_dirty_mark
    mov x0, #0
    bl ainaui_dirty_get
    cbnz w0, fail

    // 3. Two marks union & clamp: [-2, 1, 5, 4] -> [0,1,3,4], [2, 3, 20, 4] -> [2,3,14,4]
    //    Union = [0, 1, 16, 6]
    mov w0, #-2
    mov w1, #1
    mov w2, #5
    mov w3, #4
    bl ainaui_dirty_mark
    mov w0, #2
    mov w1, #3
    mov w2, #20
    mov w3, #4
    bl ainaui_dirty_mark
    ADR_ABS x19, g_rect_out
    mov x0, x19
    bl ainaui_dirty_get
    cmp w0, #1
    b.ne fail
    ldr w1, [x19, #0]
    cbnz w1, fail
    ldr w1, [x19, #4]
    cmp w1, #1
    b.ne fail
    ldr w1, [x19, #8]
    cmp w1, #16
    b.ne fail
    ldr w1, [x19, #12]
    cmp w1, #6
    b.ne fail

    // 4. Partial blit copies ONLY the dirty rect (4,5,6,3 -> 18 px = 72 B)
    ADR_ABS x0, g_src_fb
    mov w1, #4
    mov w2, #5
    mov w3, #6
    mov w4, #3
    LOAD32 w5, 0xFF112233
    bl ainaui_fb_fill_rect

    ADR_ABS x0, g_dst_fb
    ADR_ABS x1, g_src_fb
    ADR_ABS x2, g_subj_rect
    bl ainaui_fb_blit_dirty
    cmp x0, #72
    b.ne fail

    // Inside dirty rect: (4,5) must be 0xFF112233
    ADR_ABS x9, g_dst_fb_buf
    mov w10, #(5 * TEST_STR + 4 * 4)
    ldr w11, [x9, x10]
    LOAD32 w12, 0xFF112233
    cmp w11, w12
    b.ne fail

    // Outside dirty rect: (0,0) must remain 0
    ldr w11, [x9, #0]
    cbnz w11, fail

    // 5. Subjects: init + register
    bl ainaui_dirty_clear
    bl ainaui_subject_init
    ADR_ABS x0, g_subj_bright
    bl ainaui_subject_register
    cbnz w0, fail
    ADR_ABS x0, g_subj_reply
    bl ainaui_subject_register
    cbnz w0, fail

    // No-op set_u32 (128 == 128) must NOT bump version, dirty, or call observer
    mov w0, #1
    mov w1, #128
    bl ainaui_subject_set_u32
    cbnz w0, fail
    mov w0, #1
    bl ainaui_subject_version
    cbnz w0, fail
    mov x0, #0
    bl ainaui_dirty_get
    cbnz w0, fail
    ADR_ABS x9, g_obs_count
    ldr w10, [x9]
    cbnz w10, fail

    // Changed set_u32 (128 -> 200) MUST bump version=1, mark (4,5,6,3) dirty, call obs_cb
    mov w0, #1
    mov w1, #200
    bl ainaui_subject_set_u32
    cbnz w0, fail
    mov w0, #1
    bl ainaui_subject_get_u32
    cmp w0, #200
    b.ne fail
    mov w0, #1
    bl ainaui_subject_version
    cmp w0, #1
    b.ne fail
    ADR_ABS x9, g_obs_count
    ldr w10, [x9]
    cmp w10, #1
    b.ne fail
    ADR_ABS x9, g_obs_last_val
    ldr x10, [x9]
    cmp x10, #200
    b.ne fail
    ADR_ABS x19, g_rect_out
    mov x0, x19
    bl ainaui_dirty_get
    cmp w0, #1
    b.ne fail
    ldr w1, [x19, #0]
    cmp w1, #4
    b.ne fail
    ldr w1, [x19, #4]
    cmp w1, #5
    b.ne fail
    ldr w1, [x19, #8]
    cmp w1, #6
    b.ne fail
    ldr w1, [x19, #12]
    cmp w1, #3
    b.ne fail

    // 6. Pointer subject set/get
    ADR_ABS x1, msg_hello
    mov w0, #2
    bl ainaui_subject_set_ptr
    cbnz w0, fail
    mov w0, #2
    bl ainaui_subject_get_ptr
    ADR_ABS x1, msg_hello
    cmp x0, x1
    b.ne fail

    ADR_ABS x0, msg_pass
    bl puts
    b halt

obs_cb:
    ADR_ABS x9, g_obs_count
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ADR_ABS x9, g_obs_last_id
    str w0, [x9]
    ADR_ABS x9, g_obs_last_val
    str x1, [x9]
    ret

fail:
    ADR_ABS x0, msg_fail
    bl puts
halt:
    wfe
    b halt

puts:
    ADR_ABS x9, PL011_BASE
1:
    ldrb w10, [x0], #1
    cbz w10, 2f
    str w10, [x9]
    b 1b
2:
    ret
