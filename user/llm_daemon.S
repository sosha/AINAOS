// user/llm_daemon.S — Resident Background LLM Daemon & Harness Host Interface (#67, #68, #69).
//
// .llm.entry runs inside EL0 task 1 (copied cleanly from __llm_blob_start..__llm_blob_end
// into 0x4000000000). Kernel-side helpers in .text spawn/restart the daemon and query
// it over SHM (0x58000000 <-> 0x4030000000) + IPC mailboxes.

.equ SYS_EXIT,       0
.equ SYS_WRITE,      1
.equ SYS_YIELD,      2
.equ SYS_TIME,       8
.equ SYS_IPC_SEND,   12
.equ SYS_IPC_RECV,   13
.equ SYS_SHM_MAP,    14

// Shared SHM mailbox layout at PA 0x58000000 / VA 0x4030000000:
.equ SHM_MAGIC_VAL,  0x41494E41      // "AINA"
.equ SHM_MAGIC,      0x00
.equ SHM_STATUS,     0x04            // 0=INIT, 1=READY, 2=BUSY
.equ SHM_TOKS,       0x08            // u32 tokens/sec
.equ SHM_LAST_TOK,   0x0C            // u32 predicted ASCII char
.equ SHM_LOGIT_M,    0x10            // i32 round(max_logit * 1000)
.equ SHM_REQ_SEQ,    0x14            // u32 request seq (written by host/client)
.equ SHM_ACK_SEQ,    0x18            // u32 ack seq (written by daemon)
.equ SHM_REQ_CNT,    0x1C            // u32 total completed requests
.equ SHM_PROMPT,     0x20            // char[64]
.equ SHM_REPLY,      0x60            // char[96]
.equ SHM_ACT,        0xC0            // char[32]
.equ SHM_TEMP_M,     0xE0            // u32 temperature * 1000 (0 = greedy argmax)
.equ SHM_TOPK,       0xE4            // u32 top_k (<= 1 = greedy argmax)
.equ SHM_RNG,        0xE8            // u32 xorshift32 PRNG seed/state
.equ SHM_SRC,        0xEC            // u32 active weights: 0=embedded, 1=external SHM (+1MB)
.equ SHM_BENCH,      0xF0            // u32 bench request: 0=normal; else generate N continuation
                                    // tokens with no yields/EOS-stop, then auto-clear (#70)
.equ SHM_GEN_LEN,    0xF4            // u32 continuation tokens generated this request (#68)
.equ SHM_KV_BYTES,   0xF8            // u32 KV cache footprint in bytes (#181)
.equ SHM_GEN,        0x100           // char[64] generated continuation bytes, NUL-terminated (#68)
.equ SHM_EXT_OFF,    0x100000        // +1 MB inside USER_SHM_VA / PA 0x58100000

.equ TCB_STATE,      140
.equ TCB_SIZE,       688
.equ ST_UNUSED,      0
.equ ST_EXITED,      4

// =========================================================================
// EL0 Resident Daemon Image (.llm.entry — linked at offset 0 of __llm_blob_start)
// =========================================================================
.section .llm.entry, "ax"
.align 4

.global llm_daemon_entry
.type llm_daemon_entry, @function
llm_daemon_entry:
    // 1. Map >2MB private state/KV slab (4 MB at 0x4020000000);
    //    region 0 is buddy-allocated by the kernel (issue #168) - no
    //    hardcoded address, the kernel picks the buddy PA.
    mov x0, #0
    movz x1, #0x0040, lsl #16
    mov x8, #SYS_SHM_MAP
    svc #0
    cmp x0, #0
    b.lt daemon_exit_err
    mov x19, x0                      // x19 = state_buf VA

    // 2. Map shared IPC/Harness SHM (8 MB at 0x4030000000; window allows
    //    16 MB — 8 MB fits the large preset blob at +1 MB, #67)
    mov x0, #1
    movz x1, #0x0080, lsl #16
    mov x8, #SYS_SHM_MAP
    svc #0
    cmp x0, #0
    b.lt daemon_exit_err
    mov x20, x0                      // x20 = shm VA

    // Publish READY state in SHM
    str wzr, [x20, #SHM_REQ_CNT]
    str wzr, [x20, #SHM_ACK_SEQ]
    str wzr, [x20, #SHM_KV_BYTES]
    mov w9, #1
    str w9,  [x20, #SHM_STATUS]
    movz w9, #0x4E41
    movk w9, #0x4149, lsl #16        // "AINA"
    str w9,  [x20, #SHM_MAGIC]
    // Seed KV cache footprint from the embedded model header (#181) so
    // telemetry is valid before the first request (refreshed per request
    // in weights_selected when external weights are active).
    adrp x9, llm_model_blob
    add x9, x9, :lo12:llm_model_blob
    ldr w10, [x9, #0x00]             // DIM
    ldr w11, [x9, #0x08]             // LAYERS
    ldr w12, [x9, #0x14]             // MAX_SEQ
    mul w10, w10, w11
    mul w10, w10, w12
    lsl w10, w10, #3                 // * 4 bytes * 2 (K and V)
    str w10, [x20, #SHM_KV_BYTES]
    dsb ish

daemon_loop:
    // Block cleanly in SYS_IPC_RECV until a prompt request arrives
    // Frame: [sp,#0]=src_pid, [sp,#16]=msg_buf[64], [sp,#80]=bench target.
    // gen_count lives in SHM_GEN_LEN (authoritative, clobber-proof) (#68/#70).
    sub sp, sp, #112
    add x0, sp, #0                   // &src_pid
    add x1, sp, #16                  // msg_buf[64]
    mov x2, #63
    mov x3, #0                       // blocking
    mov x8, #SYS_IPC_RECV
    svc #0
    cmp x0, #0
    b.lt daemon_ipc_retry

    // Check crash-test sentinel "CRASH" in shm_prompt -> intentionally fault EL0 (#69)
    ldr w9, [x20, #SHM_PROMPT]
    movz w10, #0x5243
    movk w10, #0x5341, lsl #16       // "CRAS"
    cmp w9, w10
    b.ne 1f
    ldrb w10, [x20, #SHM_PROMPT + 4]
    cmp w10, #'H'
    b.ne 1f
    movz x9, #0x4008, lsl #16        // EL0 probe kernel VA -> clean task kill
    ldr w0, [x9]
1:
    // Mark BUSY
    mov w9, #2
    str w9, [x20, #SHM_STATUS]

    mov x8, #SYS_TIME
    svc #0
    mov x21, x0                      // x21 = t0 (ns)

    // Use external SHM weights at x20+1MB if the header says "AINA" (0x41494E41),
    // else embedded weights. Dims are read from the header at runtime (no more
    // hard-coded 32/2/128 checks) so scaled models can load via the SHM path.
    add x22, x20, #SHM_EXT_OFF
    ldr w9,  [x22, #0x18]            // magic @ 0x18
    movz w10, #0x4E41
    movk w10, #0x4149, lsl #16       // "AINA"
    cmp w9, w10
    b.ne use_emb_weights
    // sanity: DIM/FFN/LAYERS/HEADS/VOCAB/MAX_SEQ all non-zero (header is built by gen_tiny_llm.py)
    ldr w9,  [x22, #0x00]            // DIM
    cbz w9, use_emb_weights
    ldr w9,  [x22, #0x04]            // FFN
    cbz w9, use_emb_weights
    ldr w9,  [x22, #0x08]            // LAYERS
    cbz w9, use_emb_weights
    ldr w9,  [x22, #0x0C]            // HEADS
    cbz w9, use_emb_weights
    ldr w9,  [x22, #0x10]            // VOCAB
    cbz w9, use_emb_weights
    mov w9, #1
    str w9, [x20, #SHM_SRC]
    b weights_selected
use_emb_weights:
    adrp x22, llm_model_blob
    add x22, x22, :lo12:llm_model_blob
    str wzr, [x20, #SHM_SRC]
weights_selected:
    // Publish KV cache footprint for telemetry (#181):
    // LAYERS * MAX_SEQ * DIM floats * 4 bytes * 2 (K and V).
    ldr w9, [x22, #0x00]             // DIM
    ldr w10, [x22, #0x08]            // LAYERS
    ldr w11, [x22, #0x14]            // MAX_SEQ
    mul w9, w9, w10
    mul w9, w9, w11
    lsl w9, w9, #3                   // * 4 bytes * 2
    str w9, [x20, #SHM_KV_BYTES]
    // Bench request (#70): SHM_BENCH != 0 = generate that many continuation
    // tokens yield-free for a pure-compute tok/s measure. One-shot: clear it
    // now so later normal queries are unaffected. Kept on the stack frame
    // ([sp,#80]) because x25-x28 do not survive svc (#68/#70).
    ldr w9, [x20, #SHM_BENCH]        // u32 load: 64-bit ldr would straddle into SHM_GEN_LEN!
    str wzr, [x20, #SHM_BENCH]
    str x9, [sp, #80]                // bench target for this request (w9 zero-extends)
    mov x23, #0                      // pos = 0
    mov x24, #0                      // last logits ptr
    add x25, x20, #SHM_PROMPT
prompt_feed:
    cmp x23, #30
    b.hs feed_eos
    ldrb w2, [x25, x23]
    cbz w2, feed_eos
    mov x0, x22
    mov x1, x19
    mov x3, x23
    bl llm_forward_step
    mov x24, x0
    // Yield cleanly between token steps for GUI responsiveness (#118.4),
    // except in bench mode (pure-compute tok/s, #70)
    ldr x9, [sp, #80]                // bench target (stack: survives svc)
    cbnz x9, feed_no_yield
    mov x8, #SYS_YIELD
    svc #0
feed_no_yield:
    add x23, x23, #1
    b prompt_feed

feed_eos:
    mov x0, x22
    mov x1, x19
    mov x2, #10                      // '\n' EOS / prompt terminator
    mov x3, x23
    bl llm_forward_step
    mov x24, x0                      // logits_f32
    add x23, x23, #1                 // total token steps

    // Sample token (greedy argmax when SHM_TEMP_M==0 or SHM_TOPK<=1, else top-k + temp)
    bl daemon_sample
    mov w26, w0                      // w26 = top_tok
    str w26, [x20, #SHM_LAST_TOK]

    ldr s0, [x24, x26, lsl #2]
    movz w9, #0x0000
    movk w9, #0x447A, lsl #16        // 1000.0f
    fmov s1, w9
    fmul s0, s0, s1
    fcvtns w9, s0
    str w9, [x20, #SHM_LOGIT_M]

    // Continuation generation (#68): feed sampled tokens back and sample
    // again, appending each generated token byte to SHM_GEN. The first
    // sampled token is included (it IS the completion); LAST_TOK/LOGIT_M
    // above remain first-token telemetry. Normal mode: <=8 continuations,
    // stop on EOS (10).
    // Bench mode (SHM_BENCH target, stack slot [sp,#80]): that many tokens,
    // no yields, no EOS stop (#70 pure-compute tok/s). Both are bounded by
    // MAX_SEQ position room and the 64-byte GEN buffer.
    str wzr, [x20, #SHM_GEN_LEN]     // gen_count lives in SHM_GEN_LEN (survives svc/bl clobbers)
    strb wzr, [x20, #SHM_GEN]
gen_loop:
    ldr w28, [x20, #SHM_GEN_LEN]     // gen_count (authoritative; immune to clobbers)
    ldr x9, [sp, #80]                // bench target (0 = normal mode)
    cbnz x9, gen_bench_check         // bench mode: target tokens, no EOS stop
    cmp w28, #8                      // normal-mode continuation cap
    b.hs gen_done
    cmp w26, #10                     // EOS ('\n') sampled? normal mode stop
    b.eq gen_done
    b gen_pos_check
gen_bench_check:
    cmp x28, x9                      // generated >= bench target?
    b.hs gen_done
gen_pos_check:
    ldr w9, [x22, #20]               // MAX_SEQ from header
    sub w9, w9, #1
    cmp x23, x9                      // pos >= MAX_SEQ-1? keep a feed slot
    b.hs gen_done
    cmp w28, #63                     // GEN buffer space (63 bytes + NUL)?
    b.hs gen_done
    add x9, x20, #SHM_GEN
    strb w26, [x9, x28]
    add w28, w28, #1
    str w28, [x20, #SHM_GEN_LEN]
    strb wzr, [x9, x28]
    // Feed the generated token back at pos
    mov x0, x22
    mov x1, x19
    mov x2, x26
    mov x3, x23
    bl llm_forward_step
    mov x24, x0                      // new logits
    add x23, x23, #1
    ldr x9, [sp, #80]                // bench target (x25-x28 clobbered by svc below)
    cbnz x9, gen_sample              // bench mode: no yield (#70)
    mov x8, #SYS_YIELD
    svc #0
gen_sample:
    bl daemon_sample
    mov w26, w0
    b gen_loop
gen_done:

    // Measure tokens/sec = (steps * 1_000_000_000) / max(dt_ns, 1)
    mov x8, #SYS_TIME
    svc #0
    sub x9, x0, x21
    cbnz x9, 2f
    mov x9, #1
2:
    movz x10, #0xCA00
    movk x10, #0x3B9A, lsl #16       // 1,000,000,000 ns
    mul x10, x23, x10
    udiv x10, x10, x9
    str w10, [x20, #SHM_TOKS]

    // Map predicted token -> structured completion + capability action tag
    adr x27, str_rep_ping
    adr x28, str_act_ping
    cmp w26, #'A'
    b.ne 10f
    adr x27, str_rep_sys
    adr x28, str_act_sys
    b copy_out
10:
    cmp w26, #'C'
    b.ne 11f
    adr x27, str_rep_cam
    adr x28, str_act_cam
    b copy_out
11:
    cmp w26, #'W'
    b.ne 12f
    adr x27, str_rep_wifi
    adr x28, str_act_wifi
    b copy_out
12:
    cmp w26, #'P'
    b.ne 13f
    adr x27, str_rep_phone
    adr x28, str_act_phone
    b copy_out
13:
    cmp w26, #'F'
    b.ne copy_out
    adr x27, str_rep_fp
    adr x28, str_act_fp

copy_out:
    add x9, x20, #SHM_REPLY
    mov x10, #0
20:
    ldrb w11, [x27, x10]
    strb w11, [x9, x10]
    cbz w11, 21f
    add x10, x10, #1
    cmp x10, #95
    b.lo 20b
    strb wzr, [x9, x10]
21:
    add x9, x20, #SHM_ACT
    mov x11, #0
22:
    ldrb w12, [x28, x11]
    strb w12, [x9, x11]
    cbz w12, 23f
    add x11, x11, #1
    cmp x11, #31
    b.lo 22b
    strb wzr, [x9, x11]
23:
    // Publish READY + ack_seq = req_seq
    ldr w9, [x20, #SHM_REQ_CNT]
    add w9, w9, #1
    str w9, [x20, #SHM_REQ_CNT]
    ldr w9, [x20, #SHM_REQ_SEQ]
    str w9, [x20, #SHM_ACK_SEQ]
    mov w9, #1
    str w9, [x20, #SHM_STATUS]
    dsb ish

    // If caller was an EL0 task (src_pid > 0), reply over IPC mailbox too
    ldr w0, [sp, #0]
    cbz w0, daemon_ipc_retry
    add x1, x20, #SHM_REPLY
    mov x2, x10
    mov x8, #SYS_IPC_SEND
    svc #0

daemon_ipc_retry:
    add sp, sp, #112
    b daemon_loop

// daemon_sample(x20 = SHM, x22 = weights, x24 = logits) -> w0 = sampled token
// Greedy argmax when SHM_TEMP_M==0 or SHM_TOPK<=1, else temp/top-k sampling.
// Clobbers x0-x3, x8-x12, s0-s2; preserves x19-x28 (incl. x26 token holder).
// IMPORTANT: tail-branches to llm_sample_topk (b, not bl). Its greedy path
// branches to llm_argmax, whose ret must return directly to OUR caller;
// a bl here would land argmax's ret on the ret below and self-loop.
daemon_sample:
    ldr w9, [x20, #SHM_TEMP_M]
    scvtf s0, w9
    movz w10, #0x0000
    movk w10, #0x447A, lsl #16       // 1000.0f
    fmov s1, w10
    fdiv s0, s0, s1
    ldr w2, [x20, #SHM_TOPK]
    add x3, x20, #SHM_RNG
    mov x0, x24
    ldr w1, [x22, #0x10]             // VOCAB from selected weights header
    b llm_sample_topk

daemon_exit_err:
    mov x0, #1
    mov x8, #SYS_EXIT
    svc #0
    b .

str_rep_sys:   .asciz "AINA:OK [ACT:SYS.INFO]"
str_act_sys:   .asciz "SYS.INFO"
// Retired caps (#142): CAM/NET/TEL/SEC drivers are hardware-gated
// (#66/#61/#64); registry entries removed, actions now empty — the
// canned completion reports UNAVAIL and dispatches nothing.
str_rep_cam:   .asciz "CAM:UNAVAIL"
str_act_cam:   .asciz ""
str_rep_wifi:  .asciz "WIFI:UNAVAIL"
str_act_wifi:  .asciz ""
str_rep_phone: .asciz "PHONE:UNAVAIL"
str_act_phone: .asciz ""
str_rep_fp:    .asciz "FPC:UNAVAIL"
str_act_fp:    .asciz ""
str_rep_ping:  .asciz "AINA:RDY [ACT:SYS.PING]"
str_act_ping:  .asciz "SYS.PING"

// =========================================================================
// Kernel Host Interface (.text + .bss) — spawns/queries EL0 resident daemon
// =========================================================================
.section .bss
.balign 8
.global g_llm_pid
g_llm_pid:
    .zero 8
g_llm_announced:
    .zero 4

.section .text
.align 4

// llm_launch_daemon() -> x0 = daemon pid (1..7) or -1.
// Creates/restarts the EL0 resident LLM daemon and loads its image without yielding
// (safe to call from early boot Task 0 before creating peer tasks).
.global llm_launch_daemon
.type llm_launch_daemon, @function
llm_launch_daemon:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adrp x9, g_llm_pid
    add x9, x9, :lo12:g_llm_pid
    ldr x19, [x9]
    cbz x19, do_launch

    // Verify existing slot is not UNUSED or EXITED
    adrp x10, g_tcb_array
    add x10, x10, :lo12:g_tcb_array
    mov x11, #TCB_SIZE
    mul x11, x19, x11
    add x10, x10, x11
    ldr w12, [x10, #TCB_STATE]
    cmp w12, #ST_UNUSED
    b.eq do_launch
    cmp w12, #ST_EXITED
    b.eq do_launch
    mov x0, x19
    b launch_ret

do_launch:
    // Clear SHM header magic at PA 0x58000000 and announced flag before launch
    adrp x9, g_llm_announced
    add x9, x9, :lo12:g_llm_announced
    str wzr, [x9]

    movz x20, #0x5800, lsl #16
    str wzr, [x20, #SHM_MAGIC]
    str wzr, [x20, #SHM_STATUS]
    str wzr, [x20, #SHM_REQ_SEQ]
    str wzr, [x20, #SHM_ACK_SEQ]
    str wzr, [x20, #SHM_REQ_CNT]

    movz x0, #0x40, lsl #32          // USER_VA_BASE
    mov x1, #0                       // auto stack
    movz x2, #0x40, lsl #32
    movk x2, #0x1F, lsl #16          // user SP
    bl task_create_user
    cmn x0, #1
    b.eq launch_fail
    mov x19, x0                      // pid

    mov x0, x19
    mov x1, #3                       // highest: keep inference responsive
    bl task_set_priority

    // CPU affinity hint (#182): prefer CPU2 for the LLM daemon so its
    // inference loop runs alongside GUI/other cores. sched_pin_cpu falls
    // back to the online mask on single-core boots.
    mov x0, x19
    mov x1, #2
    bl sched_pin_cpu

    adrp x9, g_llm_pid
    add x9, x9, :lo12:g_llm_pid
    str x19, [x9]

    // Copy __llm_blob_start..__llm_blob_end into PA 0x50000000 + pid * 2MB
    movz x9, #0x5000, lsl #16
    lsl x10, x19, #21
    add x9, x9, x10
    adrp x10, __llm_blob_start
    add x10, x10, :lo12:__llm_blob_start
    adrp x11, __llm_blob_end
    add x11, x11, :lo12:__llm_blob_end
1:
    cmp x10, x11
    b.hs 2f
    ldr x12, [x10], #8
    str x12, [x9], #8
    b 1b
2:
    dsb ish
    ic iallu
    dsb ish
    isb
    mov x0, x19
    b launch_ret

launch_fail:
    mov x0, #-1
launch_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// llm_wait_daemon() -> x0 = daemon pid (1..7) or -1.
// Waits for the init-spawned daemon's SHM magic; NEVER spawns (#56:
// init owns the AI runtime lifecycle, the shell only queries it).
.global llm_wait_daemon
.type llm_wait_daemon, @function
llm_wait_daemon:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adrp x9, g_llm_pid
    add x9, x9, :lo12:g_llm_pid
    ldr x19, [x9]                    // daemon pid (0 until init spawns it)
    cbz x19, wait_fail
    // Dead daemon (crashed, init respawning): fail fast -- SHM magic
    // is stale from the previous incarnation and must not be trusted.
    adrp x9, g_tcb_array
    add x9, x9, :lo12:g_tcb_array
    mov x10, #TCB_SIZE
    mul x10, x19, x10
    add x9, x9, x10
    ldr w10, [x9, #TCB_STATE]
    cbz w10, wait_fail               // UNUSED
    cmp w10, #4                      // ST_EXITED
    b.eq wait_fail

    // Wait cooperatively for EL0 daemon to initialize and publish SHM magic
    mov w20, #20000
    movz x9, #0x5800, lsl #16
    movz w10, #0x4E41
    movk w10, #0x4149, lsl #16
3:
    ldr w11, [x9, #SHM_MAGIC]
    cmp w11, w10
    b.eq 4f
    stp x9, x10, [sp, #-16]!
    bl task_yield
    ldp x9, x10, [sp], #16
    subs w20, w20, #1
    b.ne 3b
    b wait_fail
4:
    adrp x9, g_llm_announced
    add x9, x9, :lo12:g_llm_announced
    ldr w10, [x9]
    cbnz w10, 5f
    mov w10, #1
    str w10, [x9]
    adr x0, msg_llm_started
    bl uart_puts
    mov x0, x19
    bl uart_putdec
    adr x0, msg_llm_crlf
    bl uart_puts
5:
    mov x0, x19
    b wait_ret
wait_fail:
    mov x0, #-1
wait_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// llm_spawn_daemon() -> x0 = daemon pid (1..7) or -1.
// Legacy wrapper: launch (guarded, returns the live pid) + wait.
// Kept for early-boot callers; the shell query path uses
// llm_wait_daemon so init remains the daemon's owner (#56).
.global llm_spawn_daemon
.type llm_spawn_daemon, @function
llm_spawn_daemon:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    bl llm_launch_daemon
    cmn x0, #1
    b.eq spawn_fail
    bl llm_wait_daemon
    b spawn_ret
spawn_fail:
    mov x0, #-1
spawn_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// llm_host_query(x0 = prompt_cstr) -> x0 = 0 on ok, -1 on error/crash
// Sends prompt via SHM + IPC mailbox to EL0 daemon and prints result (+ refreshes FB UI).
.global llm_host_query
.type llm_host_query, @function
llm_host_query:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0                      // prompt
    // Init owns the daemon lifecycle (#56): wait for the running
    // daemon only; never spawn from the shell query path.
    bl llm_wait_daemon
    cmn x0, #1
    b.eq q_fail
    mov x20, x0                      // daemon pid

    movz x21, #0x5800, lsl #16       // PA SHM
    add x9, x21, #SHM_PROMPT
    mov x10, #0
1:
    ldrb w11, [x19, x10]
    strb w11, [x9, x10]
    cbz w11, 2f
    add x10, x10, #1
    cmp x10, #63
    b.lo 1b
    strb wzr, [x9, x10]
2:
    ldr w22, [x21, #SHM_REQ_SEQ]
    add w22, w22, #1
    str w22, [x21, #SHM_REQ_SEQ]
    dsb ish

    // Post IPC wakeup message
    mov x0, x20
    mov x1, #0
    adr x2, msg_ask
    mov x3, #3
    bl ipc_post_msg

    // Yield until daemon acks or crashes (state == ST_EXITED)
    mov w9, #50000
wait_rep:
    ldr w10, [x21, #SHM_ACK_SEQ]
    cmp w10, w22
    b.eq got_rep

    adrp x11, g_tcb_array
    add x11, x11, :lo12:g_tcb_array
    mov x12, #TCB_SIZE
    mul x12, x20, x12
    add x11, x11, x12
    ldr w12, [x11, #TCB_STATE]
    cmp w12, #ST_EXITED
    b.eq q_fail

    stp x9, xzr, [sp, #-16]!
    bl task_yield
    ldp x9, xzr, [sp], #16
    subs w9, w9, #1
    b.ne wait_rep
    b q_fail

got_rep:
    adr x0, msg_q_pre
    bl uart_puts
    add x0, x21, #SHM_PROMPT
    bl uart_puts
    adr x0, msg_q_tok
    bl uart_puts
    ldr w1, [x21, #SHM_LAST_TOK]
    bl uart_putc
    adr x0, msg_q_log
    bl uart_puts
    ldr w0, [x21, #SHM_LOGIT_M]
    bl uart_putdec
    adr x0, msg_q_rate
    bl uart_puts
    ldr w0, [x21, #SHM_TOKS]
    bl uart_putdec
    adr x0, msg_q_rep
    bl uart_puts
    add x0, x21, #SHM_REPLY
    bl uart_puts
    ldr w9, [x21, #SHM_GEN_LEN]
    cbz w9, q_gen_done
    adr x0, msg_q_gen
    bl uart_puts
    add x0, x21, #SHM_GEN
    bl uart_puts
q_gen_done:
    adr x0, msg_llm_crlf
    bl uart_puts

    add x0, x21, #SHM_ACT
    mov x1, #1                       // caller class 1 = daemon action (#142)
    bl cap_invoke

    bl fb_ui_render
    mov x0, #0
    b q_done

q_fail:
    adr x0, msg_q_err
    bl uart_puts
    mov x0, #-1
q_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

#ifdef LLM_SELFTEST
.global llm_selftest
.type llm_selftest, @function
llm_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Simulate init's startup spawn (#56 supervision): production
    // queries are wait-only and rely on init having spawned it.
    bl llm_spawn_daemon

    adr x0, p_status
    bl llm_host_query
    cbnz x0, st_fail
    adr x0, p_cam
    bl llm_host_query
    cbnz x0, st_fail
    adr x0, p_wifi
    bl llm_host_query
    cbnz x0, st_fail
    adr x0, p_phone
    bl llm_host_query
    cbnz x0, st_fail
    adr x0, p_fp
    bl llm_host_query
    cbnz x0, st_fail

    // Fault resilience test (#69): crash daemon, confirm OS survives & restarts it
    adr x0, p_crash
    bl llm_host_query
    cmn x0, #1
    b.ne st_fail
    // Simulate init respawning the crashed daemon (#56 supervision).
    bl llm_spawn_daemon
    adr x0, p_status
    bl llm_host_query
    cbnz x0, st_fail

    adr x0, msg_st_pass
    bl uart_puts
    b st_done
st_fail:
    adr x0, msg_st_fail
    bl uart_puts
st_done:
    ldp x29, x30, [sp], #16
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x0, [x9, x10, lsl #3]
    mov x1, #0                       // exit code (#53)
    bl task_exit
1:
    bl task_yield
    b 1b

p_status: .asciz "status"
p_cam:    .asciz "cam"
p_wifi:   .asciz "wifi"
p_phone:  .asciz "phone"
p_fp:     .asciz "fp"
p_crash:  .asciz "CRASH"
msg_st_pass: .asciz "LLM-SELFTEST: PASS\r\n"
msg_st_fail: .asciz "LLM-SELFTEST: FAIL\r\n"
#endif

// ---------------------------------------------------------------------------
// Kernel helpers
// ---------------------------------------------------------------------------

.section .text
.align 4

// mm_buddy_query(x0 = size_bytes) -> x0 = buddy-allocated PA or 0 (#168).
// Thin wrapper so the daemon host path can request slab pages from the
// buddy allocator without each caller knowing the symbol name.
.global mm_buddy_query
.type mm_buddy_query, @function
mm_buddy_query:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl buddy_alloc
    ldp x29, x30, [sp], #16
    ret
.size mm_buddy_query, . - mm_buddy_query

.section .rodata
msg_ask:         .asciz "ASK"
msg_llm_started: .asciz "LLM: resident daemon pid="
msg_q_pre:       .asciz "LLM: prompt='"
msg_q_tok:       .asciz "' tok="
msg_q_log:       .asciz " logit_m="
msg_q_rate:      .asciz " rate="
msg_q_rep:       .asciz " tok/s reply="
msg_q_gen:       .asciz " gen="
msg_q_err:       .asciz "LLM: daemon faulted/timeout (OS alive)\r\n"
msg_llm_crlf:    .asciz "\r\n"
