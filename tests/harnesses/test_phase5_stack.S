// tests/harnesses/test_phase5_stack.S — End-to-end test of:
//   - gemma3_geglu_f32 (0 -> 0)
//   - ainaui_btn_hit_test (hit & miss)
//   - ainaui_status_update / get snapshot
//   - arm_timer_init / arm_timer_now_ms
//   - input_fake_inject_tap -> input_fake_poll -> input_pop_event
//   - stoundi_select_model (external GGUF AND embedded tiny fallback)

.include "include/asm_macros.inc"
.include "include/errno.inc"
.include "include/input_abi.inc"
.include "include/stoundi_abi.inc"

.equ PL011_BASE, 0x09000000

.section .bss
.balign 8
stack_bottom:
    .zero 8192
stack_top:
f_gate:   .zero 16
f_up:     .zero 16
f_out:    .zero 16
ev_out:   .zero EV_SIZE
fake_shm: .zero 512
arena:    .zero 4096

.section .data
.balign 8
btn_table:
    // btn 0: Stoundi tile at (100, 200, 300, 150), hit=47
    .word 100, 200, 300, 150, 47, 0xFFD47800
    .quad lbl_stoundi
    // btn 1: Settings tile at (500, 200, 300, 150), hit=60
    .word 500, 200, 300, 150, 60, 0xFF1E1E1E
    .quad lbl_settings

.section .rodata
.balign 8
tiny_gguf_start:
    .incbin "build/tiny_fixture.gguf"
tiny_gguf_end:
.balign 4
lbl_stoundi:  .asciz "Stoundi"
lbl_settings: .asciz "Settings"
stamp_str:    .asciz "beta-test qemu demo"
msg_pass:     .asciz "PHASE5_STACK_TEST: PASS\r\n"
msg_fail:     .asciz "PHASE5_STACK_TEST: FAIL\r\n"

.section .text.boot, "ax"
.global _start
_start:
    ADR_ABS x0, stack_top
    mov sp, x0

    // Enable FP/NEON at EL1
    mrs x0, cpacr_el1
    orr x0, x0, #(3 << 20)
    msr cpacr_el1, x0
    isb

    // 1. gemma3_geglu_f32(0.0, 5.0) == 0.0
    ADR_ABS x0, f_out
    ADR_ABS x1, f_gate
    ADR_ABS x2, f_up
    str wzr, [x1]
    mov w3, #5
    scvtf s0, w3
    str s0, [x2]
    mov x3, #1
    bl gemma3_geglu_f32
    ADR_ABS x0, f_out
    ldr s0, [x0]
    fcmp s0, #0.0
    b.ne fail

    // 2. ainaui_btn_hit_test: (200, 250) -> 47 ("Stoundi"); (10, 10) -> 0
    ADR_ABS x0, btn_table
    mov w1, #2
    mov w2, #200
    mov w3, #250
    bl ainaui_btn_hit_test
    cmp w0, #47
    b.ne fail
    ADR_ABS x0, btn_table
    mov w1, #2
    mov w2, #10
    mov w3, #10
    bl ainaui_btn_hit_test
    cbnz w0, fail

    // 3. ainaui_status_update / get
    mov w0, #43200
    mov w1, #4018
    mov w2, #95
    mov w3, #STOUNDI_STATUS_READY
    mov w4, #0
    ADR_ABS x5, stamp_str
    bl ainaui_status_update
    bl ainaui_status_get
    ldr w1, [x0, #0x08]              // bat_pct
    cmp w1, #95
    b.ne fail

    // 4. arm_arch_timer init + monotonic read
    bl arm_timer_init
    cbnz w0, fail
    bl arm_timer_now_ms

    // 5. input_fake -> input_core -> pop
    bl input_core_init
    cbnz w0, fail
    bl input_fake_init
    cbnz w0, fail
    mov w0, #640
    mov w1, #1100
    bl input_fake_inject_tap
    bl input_fake_poll
    cbnz w0, fail
    ADR_ABS x0, ev_out
    bl input_pop_event
    cbnz w0, fail
    ADR_ABS x0, ev_out
    ldr w1, [x0, #EV_OFF_X_I32]
    cmp w1, #640
    b.ne fail

    // 6. stoundi_select_model fallback to embedded tiny GGUF (ext=NULL)
    ADR_ABS x0, fake_shm
    mov x1, #0                       // no external reader
    mov x2, #0
    mov x3, #0
    ADR_ABS x4, tiny_gguf_start
    ADR_ABS x5, tiny_gguf_end
    sub x5, x5, x4
    ADR_ABS x6, arena
    mov x7, #4096
    bl stoundi_select_model
    cmp w0, #STOUNDI_MODEL_SRC_EMB
    b.ne fail

    // 7. stoundi_select_model prefers external storage GGUF when valid
    ADR_ABS x0, fake_shm
    ADR_ABS x1, gguf_mem_read_at
    ADR_ABS x2, tiny_gguf_start
    ADR_ABS x3, tiny_gguf_end
    sub x3, x3, x2
    ADR_ABS x4, tiny_gguf_start
    mov x5, x3
    ADR_ABS x6, arena
    mov x7, #4096
    bl stoundi_select_model
    cmp w0, #STOUNDI_MODEL_SRC_STORE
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

put_str:
    LOAD32 x1, PL011_BASE
1:
    ldrb w2, [x0], #1
    cbz w2, 2f
    str w2, [x1]
    b 1b
2:
    ret
