// kernel/lib/telemetry.S — On-device telemetry & diagnostics (#181).
//
// /proc-style diagnostics built from live kernel state, surfaced through
// the shell (`mem`, `tasks`, `llm stats`, `battery`, `uptime`, `proc`).
// All data is local: no network telemetry.
//
//   tele_meminfo   MemTotal/MemFree/MemUsed + buddy + slab stats
//   tele_uptime    ms since boot, timer ticks, idle ticks/ms
//   tele_llmstats  LLM daemon SHM stats (tok/s, requests, queue, KV cache)
//
// Per-task CPU accounting lives here (side tables indexed by task id) so
// the scheduler TCB layout (and its consumers in syscall.S/llm_daemon.S)
// stays untouched:
//   g_tele_cpu_ticks[id]  timer ticks charged to the running task
//   g_tele_task_prio[id]  fixed priority (0=background..3=highest)
//   g_tele_idle_ticks     timer ticks while the idle task (0) was current
//
// tele_tick() is called from the timer IRQ path (kernel/irq/irq.S) after
// the full interrupted context has been saved.

.section .bss
.balign 8
.global g_tele_cpu_ticks
g_tele_cpu_ticks:
    .zero 8 * 8                        // per-task CPU time, 100 Hz ticks
.global g_tele_task_prio
g_tele_task_prio:
    .zero 8 * 8                        // per-task effective scheduler priority
.global g_tele_idle_ticks
g_tele_idle_ticks:
    .zero 8 * 8                        // per-CPU idle ticks (#182)

.section .text
.align 4

// ---------------------------------------------------------------------------
// tele_tick() — charge one timer tick to the current task (IRQ context).
// Clobbers x9-x12 only.
// ---------------------------------------------------------------------------
.global tele_tick
.type tele_tick, @function
tele_tick:
    mrs x12, mpidr_el1
    and x12, x12, #0xff              // cpu id (#182)
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    ldr x10, [x9, x12, lsl #3]
    cbz x10, tele_tick_idle
    cmp x10, #8
    b.hs tele_tick_ret
    adrp x9, g_tele_cpu_ticks
    add x9, x9, :lo12:g_tele_cpu_ticks
    add x9, x9, x10, lsl #3
    ldr x11, [x9]
    add x11, x11, #1
    str x11, [x9]
    ret
tele_tick_idle:
    adrp x9, g_tele_idle_ticks
    add x9, x9, :lo12:g_tele_idle_ticks
    add x9, x9, x12, lsl #3
    ldr x11, [x9]
    add x11, x11, #1
    str x11, [x9]
tele_tick_ret:
    ret
.size tele_tick, . - tele_tick

// ---------------------------------------------------------------------------
// tele_task_reset(x0 = task id) — clear per-task telemetry for a fresh slot.
// Clobbers x9-x10 only.
// ---------------------------------------------------------------------------
.global tele_task_reset
.type tele_task_reset, @function
tele_task_reset:
    cmp x0, #8
    b.hs tele_task_reset_ret
    adrp x9, g_tele_cpu_ticks
    add x9, x9, :lo12:g_tele_cpu_ticks
    add x9, x9, x0, lsl #3
    str xzr, [x9]
    adrp x9, g_tele_task_prio
    add x9, x9, :lo12:g_tele_task_prio
    add x9, x9, x0, lsl #3
    mov x10, #1                         // normal priority by default
    str x10, [x9]
tele_task_reset_ret:
    ret
.size tele_task_reset, . - tele_task_reset

// ---------------------------------------------------------------------------
// tele_task_set_prio(x0 = task id, x1 = priority) — set scheduler priority.
// ---------------------------------------------------------------------------
.global tele_task_set_prio
.type tele_task_set_prio, @function
tele_task_set_prio:
    cmp x0, #8
    b.hs tele_task_sp_ret
    adrp x9, g_tele_task_prio
    add x9, x9, :lo12:g_tele_task_prio
    add x9, x9, x0, lsl #3
    str x1, [x9]
tele_task_sp_ret:
    ret
.size tele_task_set_prio, . - tele_task_set_prio

// tele_task_ticks(x0 = task id) -> x0 = CPU ticks (0 for invalid id).
.global tele_task_ticks
.type tele_task_ticks, @function
tele_task_ticks:
    cmp x0, #8
    b.hs tele_task_tt_zero
    adrp x9, g_tele_cpu_ticks
    add x9, x9, :lo12:g_tele_cpu_ticks
    add x9, x9, x0, lsl #3
    ldr x0, [x9]
    ret
tele_task_tt_zero:
    mov x0, #0
    ret
.size tele_task_ticks, . - tele_task_ticks

// tele_task_prio(x0 = task id) -> x0 = priority (0 for invalid id).
.global tele_task_prio
.type tele_task_prio, @function
tele_task_prio:
    cmp x0, #8
    b.hs tele_task_tp_zero
    adrp x9, g_tele_task_prio
    add x9, x9, :lo12:g_tele_task_prio
    add x9, x9, x0, lsl #3
    ldr x0, [x9]
    ret
tele_task_tp_zero:
    mov x0, #0
    ret
.size tele_task_prio, . - tele_task_prio

// tele_idle_ticks() -> x0 = timer ticks spent in the idle task.
.global tele_idle_ticks
.type tele_idle_ticks, @function
tele_idle_ticks:
    adrp x9, g_tele_idle_ticks
    add x9, x9, :lo12:g_tele_idle_ticks
    mov x0, #0
    mov x10, #0
1:
    ldr x11, [x9, x10, lsl #3]
    add x0, x0, x11
    add x10, x10, #1
    cmp x10, #8
    b.lo 1b
    ret
.size tele_idle_ticks, . - tele_idle_ticks

// ---------------------------------------------------------------------------
// tele_meminfo() — print memory diagnostics (/proc/meminfo style).
// Keeps the legacy `mem: bss_start=... bss_end=...` line first so existing
// scripts/tests keep working, then prints accurate buddy/slab stats.
// ---------------------------------------------------------------------------
.global tele_meminfo
.type tele_meminfo, @function
tele_meminfo:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    sub sp, sp, #240                   // [sp+0]: buddy stats (192 B)
                                       // [sp+192]: slab stats (32 B)

    // Legacy line: bss bounds.
    adr x0, msg_mem_bss
    bl uart_puts
    adrp x0, __bss_start
    add x0, x0, :lo12:__bss_start
    bl uart_puthex
    adr x0, msg_mem_mid
    bl uart_puts
    adrp x0, __bss_end
    add x0, x0, :lo12:__bss_end
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts

    // Buddy allocator stats.
    mov x0, sp
    bl buddy_get_stats

    adr x0, msg_mem_total
    bl uart_puts
    ldr x0, [sp, #0]                   // total bytes
    lsr x0, x0, #10
    bl uart_putdec
    adr x0, msg_kb
    bl uart_puts

    adr x0, msg_mem_free
    bl uart_puts
    ldr x0, [sp, #8]                   // free bytes
    lsr x0, x0, #10
    bl uart_putdec
    adr x0, msg_kb
    bl uart_puts

    adr x0, msg_mem_used
    bl uart_puts
    ldr x0, [sp, #16]                  // used bytes
    lsr x0, x0, #10
    bl uart_putdec
    adr x0, msg_kb
    bl uart_puts

    adr x0, msg_buddy_free_blocks
    bl uart_puts
    ldr x0, [sp, #24]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    adr x0, msg_buddy_alloc_blocks
    bl uart_puts
    ldr x0, [sp, #32]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    adr x0, msg_buddy_largest
    bl uart_puts
    ldr x0, [sp, #40]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    adr x0, msg_buddy_allocs
    bl uart_puts
    ldr x0, [sp, #48]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    adr x0, msg_buddy_frees
    bl uart_puts
    ldr x0, [sp, #56]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    adr x0, msg_buddy_byorder
    bl uart_puts
    mov x19, #0                        // order 0..14
mifo_order_loop:
    cmp x19, #15
    b.hs mifo_order_done
    add x9, x19, #8
    add x9, sp, x9, lsl #3
    ldr x0, [x9]
    bl uart_putdec
    adr x0, msg_space
    bl uart_puts
    add x19, x19, #1
    b mifo_order_loop
mifo_order_done:
    adr x0, msg_crlf
    bl uart_puts

    // Slab allocator stats.
    add x0, sp, #192
    bl slab_get_stats

    adr x0, msg_slab_caches
    bl uart_puts
    ldr x0, [sp, #192]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    adr x0, msg_slab_total
    bl uart_puts
    ldr x0, [sp, #200]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    adr x0, msg_slab_used
    bl uart_puts
    ldr x0, [sp, #208]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    adr x0, msg_slab_bytes
    bl uart_puts
    ldr x0, [sp, #216]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    add sp, sp, #240
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size tele_meminfo, . - tele_meminfo

// ---------------------------------------------------------------------------
// tele_uptime() — ms since boot, timer ticks, idle ticks and idle ms.
// Format keeps the legacy "uptime: N ms ticks=N" prefix.
// ---------------------------------------------------------------------------
.global tele_uptime
.type tele_uptime, @function
tele_uptime:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adr x0, msg_uptime
    bl uart_puts
    bl timer_uptime_ms
    bl uart_putdec
    adr x0, msg_ms
    bl uart_puts
    bl timer_tick_count
    bl uart_putdec
    adr x0, msg_idle_ticks
    bl uart_puts
    bl tele_idle_ticks
    bl uart_putdec
    adr x0, msg_idle_ms
    bl uart_puts
    // idle_ms = idle_ticks * 10 (timer tick = 100 Hz)
    bl tele_idle_ticks
    mov x9, #10
    mul x0, x0, x9
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size tele_uptime, . - tele_uptime

// ---------------------------------------------------------------------------
// tele_llmstats() — LLM daemon stats from the shared mailbox at PA 0x58000000.
//   magic +0x00, status +0x04, tok/s +0x08, req_seq +0x14, ack_seq +0x18,
//   req_cnt +0x1C, src +0xEC, kv_cache_bytes +0xF8 (u32 each).
// ---------------------------------------------------------------------------
.global tele_llmstats
.type tele_llmstats, @function
tele_llmstats:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    movz x19, #0x5800, lsl #16        // SHM PA (identity mapped)

    adr x0, msg_llm_hdr
    bl uart_puts

    // Magic
    adr x0, msg_llm_magic
    bl uart_puts
    ldr w0, [x19, #0x00]
    movz w9, #0x4E41
    movk w9, #0x4149, lsl #16         // "AINA"
    cmp w0, w9
    b.ne 1f
    adr x0, msg_ok
    b 2f
1:
    adr x0, msg_absent
2:
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts

    // Status
    adr x0, msg_llm_status
    bl uart_puts
    ldr w0, [x19, #0x04]
    cmp w0, #1
    b.eq 3f
    cmp w0, #2
    b.eq 4f
    cmp w0, #0
    b.eq 5f
    adr x0, msg_status_unknown
    b 6f
3:
    adr x0, msg_status_ready
    b 6f
4:
    adr x0, msg_status_busy
    b 6f
5:
    adr x0, msg_status_init
6:
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts

    // tokens/sec
    adr x0, msg_llm_rate
    bl uart_puts
    ldr w0, [x19, #0x08]
    bl uart_putdec
    adr x0, msg_tok_s
    bl uart_puts

    // requests completed
    adr x0, msg_llm_requests
    bl uart_puts
    ldr w0, [x19, #0x1C]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    // queue depth = req_seq - ack_seq (in-flight requests)
    adr x0, msg_llm_queue
    bl uart_puts
    ldr w21, [x19, #0x14]             // req_seq
    ldr w22, [x19, #0x18]             // ack_seq
    sub x0, x21, x22
    cmp x21, x22
    csel x0, x0, xzr, hs
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts

    // KV cache size
    adr x0, msg_llm_kv
    bl uart_puts
    ldr w20, [x19, #0xF8]
    mov x0, x20
    bl uart_putdec
    adr x0, msg_bytes
    bl uart_puts
    adr x0, msg_open_paren
    bl uart_puts
    lsr x0, x20, #10
    bl uart_putdec
    adr x0, msg_kb_paren
    bl uart_puts

    // Active weights source
    adr x0, msg_llm_weights
    bl uart_puts
    ldr w0, [x19, #0xEC]
    cmp w0, #1
    b.eq 7f
    adr x0, msg_weights_emb
    b 8f
7:
    adr x0, msg_weights_ext
8:
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts

    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size tele_llmstats, . - tele_llmstats

.section .rodata
msg_crlf:            .asciz "\r\n"
msg_space:           .asciz " "
msg_kb:              .asciz " kB\r\n"
msg_bytes:           .asciz " bytes"
msg_open_paren:      .asciz " ("
msg_kb_paren:        .asciz " kB)\r\n"
msg_ms:              .asciz " ms ticks="
msg_idle_ticks:      .asciz " idle="
msg_idle_ms:         .asciz " idle_ms="

msg_mem_bss:         .asciz "mem: bss_start=0x"
msg_mem_mid:         .asciz " bss_end=0x"
msg_mem_total:       .asciz "MemTotal:        "
msg_mem_free:        .asciz "MemFree:         "
msg_mem_used:        .asciz "MemUsed:         "
msg_buddy_free_blocks:  .asciz "BuddyFreeBlocks: "
msg_buddy_alloc_blocks: .asciz "BuddyAllocBlocks: "
msg_buddy_largest:   .asciz "BuddyLargestOrder: "
msg_buddy_allocs:    .asciz "BuddyAllocs:     "
msg_buddy_frees:     .asciz "BuddyFrees:      "
msg_buddy_byorder:   .asciz "BuddyFreeByOrder: "
msg_slab_caches:     .asciz "SlabCaches:      "
msg_slab_total:      .asciz "SlabObjectsTotal: "
msg_slab_used:       .asciz "SlabObjectsUsed: "
msg_slab_bytes:      .asciz "SlabBytes:       "

msg_uptime:          .asciz "uptime: "

msg_llm_hdr:         .asciz "LLM stats:\r\n"
msg_llm_magic:       .asciz "magic:  "
msg_ok:              .asciz "OK"
msg_absent:          .asciz "ABSENT"
msg_llm_status:      .asciz "status: "
msg_status_init:     .asciz "INIT"
msg_status_ready:    .asciz "READY"
msg_status_busy:     .asciz "BUSY"
msg_status_unknown:  .asciz "UNKNOWN"
msg_llm_rate:        .asciz "tokens/sec: "
msg_tok_s:           .asciz " tok/s\r\n"
msg_llm_requests:    .asciz "requests: "
msg_llm_queue:       .asciz "queue_depth: "
msg_llm_kv:          .asciz "kv_cache: "
msg_llm_weights:     .asciz "weights: "
msg_weights_emb:     .asciz "embedded"
msg_weights_ext:     .asciz "external"
