// kernel/shell/shell.S — AINAOS interactive shell (issue #26).
//
// Runs as a kernel task (task 1). Input arrives through the UART RX ring
// (hal/uart_hal.S, issue #22); when the ring is empty the task parks in wfi
// and the timer/UART IRQ wakes it. All output is polled UART TX.
//
// Commands: help, echo, history, uptime, tasks, irq, mem, peek, poke, debug,
// panic, reboot, poweroff. peek/poke go through the guarded accessors in
// kernel/irq/fault.S, so a bad address returns instead of panicking, and they
// are gated behind the runtime `debug` flag.
//
// The line editor supports backspace and command history (up/down arrows,
// plus the `history` command).
//
// Issue #26.

.section .bss
.balign 8
shell_line:
    .skip 128
.balign 8
shell_cmd:
    .skip 32

// Command history: 8 entries of 128 bytes, stored as a ring.
.balign 8
g_shell_debug:
    .skip 8                          // 1 = peek/poke allowed (set at run)
hist_count:
    .skip 8                          // valid entries (<= HIST_MAX)
hist_next:
    .skip 8                          // ring slot for the next push
hist_view:
    .skip 8                          // current browse position in readline
hist_buf:
    .skip 128 * 8

.equ HIST_MAX, 8
.equ HIST_LINE, 128

.section .text
.align 4

// ------------------------------------------------------------
// shell_entry — task entry point.
// ------------------------------------------------------------
.global shell_entry
.type shell_entry, @function
shell_entry:
    bl shell_run
1:
    wfi
    b 1b

// ------------------------------------------------------------
// shell_run — banner, then read/execute loop.
// ------------------------------------------------------------
.type shell_run, @function
shell_run:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // peek/poke are enabled by default; `debug off` disables them.
    adrp x9, g_shell_debug
    add x9, x9, :lo12:g_shell_debug
    mov x10, #1
    str x10, [x9]

    adr x0, msg_banner
    bl uart_puts

#ifdef UART_MT6795
    bl kpd_init
    bl touch_probe
    // Resident LLM startup inference (#69): start PID daemon & run initial status prompt
    adr x0, arg_llm_def
    bl llm_host_query
#endif
    bl fb_ui_render

shell_prompt:
    adr x0, msg_prompt
    bl uart_puts

    adrp x0, shell_line
    add x0, x0, :lo12:shell_line
    bl shell_readline

    adrp x0, shell_line
    add x0, x0, :lo12:shell_line
    bl shell_execute

    b shell_prompt

// ------------------------------------------------------------
// shell_readline(x0 = buffer) -> x0 = length.
// Blocks: wfi while the ring is empty. Handles CR/LF, backspace, DEL,
// printable ASCII, and up/down arrows for command history. Echoes characters
// as they arrive.
// ------------------------------------------------------------
.type shell_readline, @function
shell_readline:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov x19, x0                      // buffer
    mov x20, #0                      // length

    // Start browsing at "new line" (view == count).
    adrp x9, hist_count
    add x9, x9, :lo12:hist_count
    ldr x10, [x9]
    adrp x9, hist_view
    add x9, x9, :lo12:hist_view
    str x10, [x9]

rl_loop:
    bl uart_getc_nb
    cmn w0, #1                       // -1 = empty
    b.ne rl_got
    // With RX IRQs routed, sleep until the handler fills the ring. In polled
    // mode (RX IRQ not wired, e.g. MT6795) keep polling so no bytes are lost,
    // and check hardware keypad buttons to navigate UI without a UART cable.
    adrp x9, g_uart_irq
    add x9, x9, :lo12:g_uart_irq
    ldr x9, [x9]
    cbnz x9, rl_wfi
#ifdef UART_MT6795
    bl kpd_poll
    cbz x0, rl_loop
    bl kpd_dispatch_event
#endif
    b rl_loop
rl_wfi:
    wfi
    b rl_loop

rl_got:
    cmp w0, #0x1b                    // ESC: ANSI arrow sequence
    b.eq rl_esc
    cmp w0, #0x0d                    // CR
    b.eq rl_eol
    cmp w0, #0x0a                    // LF
    b.eq rl_eol
    cmp w0, #0x7f                    // DEL
    b.eq rl_back
    cmp w0, #0x08                    // BS
    b.eq rl_back
    cmp w0, #0x20
    b.lo rl_loop                     // ignore other control chars
    cmp w0, #0x7e
    b.hi rl_loop
    cmp x20, #126                    // leave room for NUL
    b.ge rl_loop
    strb w0, [x19, x20]
    add x20, x20, #1
    mov w1, w0
    bl uart_putc
    b rl_loop

rl_back:
    cbz x20, rl_loop
    sub x20, x20, #1
    mov w1, #0x08                    // "\b \b"
    bl uart_putc
    mov w1, #0x20
    bl uart_putc
    mov w1, #0x08
    bl uart_putc
    b rl_loop

// ---- history navigation & ANSI/CSI escape decoder (#114) ----------------
// Poll up to ~50 ms for an escape continuation byte so standalone Esc doesn't
// block shell_readline forever, while still allowing paced UART byte streams.
rl_esc_getc_tmo:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov w19, #1000                   // 1000 * 50 us = 50 ms
1:
    bl uart_getc_nb
    cmn w0, #1
    b.ne 2f
    mov x0, #50
    bl udelay
    subs w19, w19, #1
    b.ne 1b
    mov w0, #-1
2:
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

rl_esc:
    bl rl_esc_getc_tmo
    cmn w0, #1
    b.eq rl_esc_standalone
    cmp w0, #'['
    b.eq rl_csi
    cmp w0, #'O'                     // SS3 (VT100 application arrows)
    b.ne rl_loop
    bl rl_esc_getc_tmo
    cmp w0, #'A'
    b.eq rl_up
    cmp w0, #'B'
    b.eq rl_down
    b rl_loop

rl_esc_standalone:
    b rl_clear

rl_csi:
    mov w21, #0                      // first CSI byte / param tracker
1:
    bl rl_esc_getc_tmo
    cmn w0, #1
    b.eq rl_loop
    cmp w0, #0x40
    b.lo 2f                          // parameter/intermediate byte (0x20..0x3F)
    cmp w0, #0x7e
    b.hi 1b
    // Final CSI byte in 0x40..0x7E
    cmp w0, #'A'                     // up
    b.eq rl_up
    cmp w0, #'B'                     // down
    b.eq rl_down
    cmp w0, #'~'                     // Delete / PgUp / PgDn / Home / End
    b.ne rl_loop
    cmp w21, #'3'                    // ESC [ 3 ~ (Delete -> backspace-like or ignore)
    b.eq rl_back
    b rl_loop
2:
    cbnz w21, 1b
    mov w21, w0
    b 1b

rl_up:
    adrp x9, hist_view
    add x9, x9, :lo12:hist_view
    ldr x10, [x9]
    cbz x10, rl_loop                 // already at the oldest entry
    sub x10, x10, #1
    str x10, [x9]
    mov x0, x10
    bl hist_at
    b rl_show

rl_down:
    adrp x9, hist_view
    add x9, x9, :lo12:hist_view
    ldr x10, [x9]
    adrp x11, hist_count
    add x11, x11, :lo12:hist_count
    ldr x11, [x11]
    cmp x10, x11
    b.ge rl_loop                     // already at the new line
    add x10, x10, #1
    str x10, [x9]
    cmp x10, x11
    b.eq rl_clear                    // past the newest entry: empty line
    mov x0, x10
    bl hist_at
    b rl_show

rl_clear:
    mov x20, #0
    mov w9, #0
    strb w9, [x19]
    b rl_redraw

rl_show:                             // x0 = history entry
    mov x9, #0
1:
    ldrb w10, [x0, x9]
    cbz w10, 2f
    cmp x9, #126
    b.ge 2f
    strb w10, [x19, x9]
    add x9, x9, #1
    b 1b
2:
    strb wzr, [x19, x9]
    mov x20, x9
    b rl_redraw

rl_redraw:
    adr x0, msg_erase                // "\r\033[K" then prompt + line
    bl uart_puts
    adr x0, msg_prompt
    bl uart_puts
    mov x0, x19
    mov x1, x20
    bl uart_write_n
    b rl_loop

rl_eol:
    mov w9, #0
    strb w9, [x19, x20]              // NUL-terminate
    cbz x20, 1f
    mov x0, x19
    mov x1, x20
    bl hist_push
1:
    mov w1, #0x0d
    bl uart_putc
    mov w1, #0x0a
    bl uart_putc
    mov x0, x20
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// uart_getc_block -> w0 = next byte, blocking. Preserves x19/x20.
// ------------------------------------------------------------
.type uart_getc_block, @function
uart_getc_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
1:
    bl uart_getc_nb
    cmn w0, #1
    b.ne 2f
    adrp x9, g_uart_irq
    add x9, x9, :lo12:g_uart_irq
    ldr x9, [x9]
    cbz x9, 1b                       // polled mode: keep polling
    wfi
    b 1b
2:
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// uart_write_n(x0 = ptr, x1 = len) — write len bytes.
// ------------------------------------------------------------
.type uart_write_n, @function
uart_write_n:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x21, x22, [sp, #-16]!
    mov x21, x0
    mov x22, x1
1:
    cbz x22, 2f
    ldrb w1, [x21], #1
    bl uart_putc
    sub x22, x22, #1
    b 1b
2:
    ldp x21, x22, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// hist_push(x0 = line, x1 = len) — append a line to the history ring.
// Preserves x19/x20.
// ------------------------------------------------------------
.type hist_push, @function
hist_push:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1

    adrp x9, hist_next
    add x9, x9, :lo12:hist_next
    ldr x21, [x9]                    // ring slot 0..7
    lsl x22, x21, #7                 // slot * 128
    adrp x10, hist_buf
    add x10, x10, :lo12:hist_buf
    add x22, x10, x22                // destination

    mov x9, #0
1:
    cmp x9, x20
    b.ge 2f
    cmp x9, #126
    b.ge 2f
    ldrb w10, [x19, x9]
    strb w10, [x22, x9]
    add x9, x9, #1
    b 1b
2:
    strb wzr, [x22, x9]

    adrp x9, hist_next
    add x9, x9, :lo12:hist_next
    add x10, x21, #1
    and x10, x10, #7
    str x10, [x9]

    adrp x9, hist_count
    add x9, x9, :lo12:hist_count
    ldr x10, [x9]
    cmp x10, #HIST_MAX
    b.ge 3f
    add x10, x10, #1
    str x10, [x9]
3:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// hist_at(x0 = logical index 0..count-1) -> x0 = entry pointer.
// ------------------------------------------------------------
.type hist_at, @function
hist_at:
    adrp x9, hist_next
    add x9, x9, :lo12:hist_next
    ldr x9, [x9]                     // next
    adrp x10, hist_count
    add x10, x10, :lo12:hist_count
    ldr x10, [x10]                   // count
    sub x9, x9, x10                  // oldest = next - count
    add x9, x9, x0                   // + logical index
    and x9, x9, #7
    lsl x9, x9, #7
    adrp x10, hist_buf
    add x10, x10, :lo12:hist_buf
    add x0, x10, x9
    ret

// ------------------------------------------------------------
// shell_execute(x0 = line) — tokenise and dispatch.
// ------------------------------------------------------------
.type shell_execute, @function
shell_execute:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                      // cursor

    // Skip leading spaces.
1:
    ldrb w0, [x19]
    cmp w0, #0x20
    b.ne 2f
    add x19, x19, #1
    b 1b
2:
    cbz w0, exec_done                // empty line

    // Copy the command token into shell_cmd (max 31 chars).
    mov x9, #0
    adrp x10, shell_cmd
    add x10, x10, :lo12:shell_cmd
3:
    ldrb w0, [x19]
    cbz w0, 4f
    cmp w0, #0x20
    b.eq 4f
    cmp x9, #31
    b.ge 5f
    strb w0, [x10, x9]
    add x9, x9, #1
5:
    add x19, x19, #1
    b 3b
4:
    mov w0, #0
    strb w0, [x10, x9]               // NUL-terminate the token

    // Skip spaces to the argument string.
6:
    ldrb w0, [x19]
    cmp w0, #0x20
    b.ne 7f
    add x19, x19, #1
    b 6b
7:
    // x19 = args (possibly empty)

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_help
    bl str_eq
    cbnz w0, do_help

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_echo
    bl str_eq
    cbnz w0, do_echo

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_history
    bl str_eq
    cbnz w0, do_history

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_debug
    bl str_eq
    cbnz w0, do_debug

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_uptime
    bl str_eq
    cbnz w0, do_uptime

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_tasks
    bl str_eq
    cbnz w0, do_tasks

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_irq
    bl str_eq
    cbnz w0, do_irq

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_mem
    bl str_eq
    cbnz w0, do_mem

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_peek
    bl str_eq
    cbnz w0, do_peek

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_poke
    bl str_eq
    cbnz w0, do_poke

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_panic
    bl str_eq
    cbnz w0, do_panic

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_reboot
    bl str_eq
    cbnz w0, do_reboot

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_poweroff
    bl str_eq
    cbnz w0, do_poweroff

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_ui
    bl str_eq
    cbnz w0, do_ui

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_llm
    bl str_eq
    cbnz w0, do_llm

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_cap
    bl str_eq
    cbnz w0, do_cap

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_tap
    bl str_eq
    cbnz w0, do_tap

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_screen
    bl str_eq
    cbnz w0, do_screen

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_drawer
    bl str_eq
    cbnz w0, do_drawer

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_focus
    bl str_eq
    cbnz w0, do_focus

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_kpd
    bl str_eq
    cbnz w0, do_kpd

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_touch
    bl str_eq
    cbnz w0, do_touch

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_i2c
    bl str_eq
    cbnz w0, do_i2c

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_battery
    bl str_eq
    cbnz w0, do_battery

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_harness
    bl str_eq
    cbnz w0, do_harness_cmd

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_mmc
    bl str_eq
    cbnz w0, do_mmc

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_gpt
    bl str_eq
    cbnz w0, do_gpt

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_part
    bl str_eq
    cbnz w0, do_part

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_expdb
    bl str_eq
    cbnz w0, do_expdb

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_expdbdump
    bl str_eq
    cbnz w0, do_expdbdump

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_stage2
    bl str_eq
    cbnz w0, do_stage2

    b do_unknown

do_help:
    adr x0, msg_help
    bl uart_puts
    b exec_done

do_echo:
    mov x0, x19
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_history:
    adr x0, msg_hist_hdr
    bl uart_puts
    adrp x9, hist_count
    add x9, x9, :lo12:hist_count
    ldr x22, [x9]                    // count
    mov x20, #0                      // logical index
h_loop:
    cmp x20, x22
    b.ge exec_done
    mov x0, x20
    bl hist_at
    mov x21, x0                      // entry pointer
    adr x0, msg_hist_sep
    bl uart_puts
    add x0, x20, #1                  // 1-based numbering
    bl uart_putdec
    adr x0, msg_hist_sep2
    bl uart_puts
    mov x0, x21
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts
    add x20, x20, #1
    b h_loop

do_debug:
    // `debug on` / `debug off` toggles the peek/poke gate; `debug` shows it.
    ldrb w0, [x19]
    cbz w0, d_show
    mov x0, x19
    adr x1, arg_on
    bl str_eq
    cbnz w0, d_on
    mov x0, x19
    adr x1, arg_off
    bl str_eq
    cbnz w0, d_off
    b d_show
d_on:
    mov x9, #1
    b d_set
d_off:
    mov x9, #0
d_set:
    adrp x10, g_shell_debug
    add x10, x10, :lo12:g_shell_debug
    str x9, [x10]
d_show:
    adr x0, msg_debug
    bl uart_puts
    adrp x9, g_shell_debug
    add x9, x9, :lo12:g_shell_debug
    ldr x0, [x9]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_uptime:
    adr x0, msg_uptime
    bl uart_puts
    bl timer_uptime_ms
    bl uart_putdec
    adr x0, msg_ticks
    bl uart_puts
    bl timer_tick_count
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_tasks:
    bl task_dump
    b exec_done

do_irq:
    adr x0, msg_irq
    bl uart_puts
    adrp x9, g_irq_counter
    add x9, x9, :lo12:g_irq_counter
    ldr x0, [x9]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_mem:
    adr x0, msg_mem
    bl uart_puts
    adrp x0, __bss_start
    add x0, x0, :lo12:__bss_start
    bl uart_puthex
    adr x0, msg_mem_bss
    bl uart_puts
    adrp x0, __bss_end
    add x0, x0, :lo12:__bss_end
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_peek:
    bl debug_guard
    cbnz w0, exec_done
    mov x0, x19
    bl parse_hex
    cbnz w2, 1f
    adr x0, msg_badhex
    bl uart_puts
    b exec_done
1:
    mov x20, x0                      // address
    adr x0, msg_peek
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_eq
    bl uart_puts
    mov x1, x20
    bl peek
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_poke:
    bl debug_guard
    cbnz w0, exec_done
    mov x0, x19
    bl parse_hex
    cbnz w2, 1f
    adr x0, msg_badhex
    bl uart_puts
    b exec_done
1:
    mov x20, x0                      // address
    mov x0, x1                       // next token
    bl parse_hex
    cbnz w2, 2f
    adr x0, msg_badhex
    bl uart_puts
    b exec_done
2:
    mov x2, x0                       // value
    mov x1, x20                      // address
    bl poke
    mov x20, x0                      // 0 = ok, 1 = fault
    adr x0, msg_poke
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_panic:
    adr x0, msg_panic
    bl uart_puts
    brk #0                           // synchronous exception -> fault dump
    b exec_done

// PSCI conduit mirrors smp.S/syscall.S: SMC to EL3 on MT6795 (stock
// DTB method = "smc"), HVC under QEMU (SMC is UNDEFINED without EL3).
// On success the call never returns; refusal falls through to the
// TOPRGU watchdog reset (#48). `reboot --fallback` skips PSCI so the
// resetself QEMU image can exercise the fallback without EL3.
do_reboot:
    mov x0, x19
    adr x1, arg_fallback
    bl str_eq
    cbnz w0, do_reboot_fb
    adr x0, msg_reboot
    bl uart_puts
    movz x0, #0x0009
    movk x0, #0x8400, lsl #16        // PSCI SYSTEM_RESET
#ifdef UART_MT6795
    smc #0
#else
    hvc #0
#endif
    adr x0, msg_reboot_fail
    bl uart_puts
do_reboot_fb:
    adr x0, msg_reboot_fb
    bl uart_puts
    bl platform_reset_fallback
    adr x0, msg_reboot_fb_ret
    bl uart_puts
    b exec_done

do_poweroff:
    mov x0, x19
    adr x1, arg_fallback
    bl str_eq
    cbnz w0, do_poweroff_fb
    adr x0, msg_poweroff
    bl uart_puts
    movz x0, #0x0008
    movk x0, #0x8400, lsl #16        // PSCI SYSTEM_OFF
#ifdef UART_MT6795
    smc #0
#else
    hvc #0
#endif
    adr x0, msg_poweroff_fail
    bl uart_puts
do_poweroff_fb:
    adr x0, msg_poweroff_fb
    bl uart_puts
    bl platform_reset_fallback
    adr x0, msg_poweroff_fb_ret
    bl uart_puts
    b exec_done

do_ui:
    mov x0, x19
10:
    ldrb w9, [x0]
    cmp w9, #0x20
    b.ne 11f
    add x0, x0, #1
    b 10b
11:
    cbz w9, 1f                       // no args: re-render active framebuffer
    bl debug_guard
    cbnz w0, exec_done
    mov x0, x19
    bl parse_hex
    cbz w2, 2f
    mov x20, x0
    bl fb_is_valid_ram
    cbz w0, 2f
    mov x0, x20
    mov x1, #1440
    mov x2, #2560
    mov x3, #5760
    bl fb_set_mode
    b 1f
2:
    adr x0, msg_badhex
    bl uart_puts
    b exec_done
1:
    bl fb_ui_render
    adr x0, msg_ui
    bl uart_puts
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x0, [x9]
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_llm:
    mov x0, x19
10:
    ldrb w9, [x0]
    cmp w9, #0x20
    b.ne 11f
    add x0, x0, #1
    b 10b
11:
    cbnz w9, 12f
    adr x0, arg_llm_def
12:
    // "llm bench [n]": set one-shot SHM_BENCH=n (default 32), then run the
    // standard status prompt; daemon generates n yield-free continuations
    // and reports pure-compute tok/s in SHM_TOKS (#70).
    ldrb w9, [x0, #0]
    cmp w9, #'b'
    b.ne llm_query
    ldrb w9, [x0, #1]
    cmp w9, #'e'
    b.ne llm_query
    ldrb w9, [x0, #2]
    cmp w9, #'n'
    b.ne llm_query
    ldrb w9, [x0, #3]
    cmp w9, #'c'
    b.ne llm_query
    ldrb w9, [x0, #4]
    cmp w9, #'h'
    b.ne llm_query
    ldrb w9, [x0, #5]
    cbz w9, llm_bench_def
    cmp w9, #0x20
    b.ne llm_query                 // e.g. "benchmark" -> normal prompt path
    add x0, x0, #5
    bl parse_dec                   // x0 = val, w2 = 1 ok
    cbnz w2, llm_bench_set
llm_bench_def:
    mov x0, #32
llm_bench_set:
    cmp x0, #1
    b.lo llm_bench_def             // n==0 -> default (0 would mean normal mode)
    cmp x0, #63
    mov w9, #63
    csel x0, x0, x9, ls            // cap at GEN buffer size
    movz x1, #0x5800, lsl #16      // PA SHM
    str w0, [x1, #0xF0]            // SHM_BENCH (one-shot; daemon clears it)
    adr x0, arg_llm_def            // fixed bench prompt "status"
llm_query:
    bl llm_host_query
    b exec_done

// skip_ws(x0) -> x0 pointing to first non-space byte
skip_ws:
1:
    ldrb w9, [x0]
    cmp w9, #0x20
    b.ne 2f
    add x0, x0, #1
    b 1b
2:
    ret

// parse_dec(x0) -> x0 = val, x1 = next ptr, w2 = 1 ok / 0 fail
parse_dec:
10:
    ldrb w9, [x0]
    cmp w9, #0x20
    b.ne 11f
    add x0, x0, #1
    b 10b
11:
    mov x3, #0
    mov w2, #0
    mov x4, #10
1:
    ldrb w5, [x0]
    cmp w5, #'0'
    b.lo 2f
    cmp w5, #'9'
    b.hi 2f
    sub w5, w5, #'0'
    mul x3, x3, x4
    add x3, x3, x5
    mov w2, #1
    add x0, x0, #1
    b 1b
2:
    mov x1, x0
    mov x0, x3
    ret

do_cap:
    mov x0, x19
    bl skip_ws
    ldrb w9, [x0]
    cbnz w9, 1f
    bl cap_dump
    b exec_done
1:
    bl cap_invoke
    cmn x0, #1
    b.ne 2f
    adr x0, msg_cap_unk
    bl uart_puts
    b exec_done
2:
    bl cap_get_last
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_tap:
    mov x0, x19
    bl parse_dec
    cbz w2, tap_bad
    mov x20, x0                      // x
    mov x0, x1
    bl parse_dec
    cbz w2, tap_bad
    mov x1, x0                       // y
    mov x0, x20
    bl ui_tap
    mov x20, x0
    adr x0, msg_tap_hit
    bl uart_puts
    mov x0, x20
    cmn x0, #1
    b.ne 1f
    adr x0, msg_none
    bl uart_puts
    b exec_done
1:
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b exec_done
tap_bad:
    adr x0, msg_badhex
    bl uart_puts
    b exec_done

// harness — jump straight to the Diagnostics dashboard (screen 0, Phase 3)
do_harness_cmd:
    mov w0, #0
    bl ui_set_screen
    adr x0, msg_harness_ok
    bl uart_puts
    b exec_done

do_screen:
    mov x0, x19
    bl skip_ws
    mov x20, x0
    adr x1, arg_home
    bl str_eq
    mov w21, #6                      // Phase 3: home = Lumen HOME (diagnostics = 0)
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_lock
    bl str_eq
    mov w21, #1
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_harness
    bl str_eq
    mov w21, #2
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_console
    bl str_eq
    mov w21, #3
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_demo
    bl str_eq
    mov w21, #4
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_start
    bl str_eq
    mov w21, #5
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_diag
    bl str_eq
    mov w21, #0
    cbz w0, tap_bad
1:
    mov w0, w21
    bl ui_set_screen
    adr x0, msg_screen_ok
    bl uart_puts
    mov x0, x20
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_drawer:
    mov x0, x19
    bl skip_ws
    mov x20, x0
    adr x1, arg_core
    bl str_eq
    mov w21, #0
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_capture
    bl str_eq
    mov w21, #1
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_tools
    bl str_eq
    mov w21, #2
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_system
    bl str_eq
    mov w21, #3
    cbz w0, tap_bad
1:
    mov w0, w21
    bl ui_set_drawer
    adr x0, msg_drawer_ok
    bl uart_puts
    mov x0, x20
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_focus:
    mov x0, x19
    bl parse_dec
    cbz w2, tap_bad
    bl ui_set_focus
    adr x0, msg_focus_ok
    bl uart_puts
    b exec_done

// kpd [<mask_dec> [<hold_ms_dec>]] — status or injected debounced press/hold/release test
do_kpd:
    mov x0, x19
    bl parse_dec
    cbnz w2, 1f
    bl kpd_status
    b exec_done
1:
    mov x20, x0                      // mask
    mov x0, x1
    bl parse_dec
    mov w21, #40                     // default short press 40 ms
    cbz w2, 2f
    mov w21, w0
2:
    mov w0, w20
    bl kpd_inject
    bl kpd_poll                      // detect edge change
    mov x0, #35000
    bl udelay                        // settle past 30ms debounce
    bl kpd_poll                      // latch debounced press
    cmp w21, #600
    b.lo 3f
    mov x0, x21
    bl task_sleep                    // hold past 600ms long-press threshold
    bl kpd_poll                      // emit KPD_EVT_LONG cleanly (one-shot)
    mov x22, x0
    mov x0, #0
    bl kpd_inject
    bl kpd_poll
    mov x0, #35000
    bl udelay
    bl kpd_poll
    b 4f
3:
    mov x0, #0
    bl kpd_inject
    bl kpd_poll
    mov x0, #35000
    bl udelay
    bl kpd_poll                      // emit release short event
    mov x22, x0
4:
    mov x0, x22
    bl kpd_dispatch_event
    adr x0, msg_kpd_evt
    bl uart_puts
    mov x0, x22
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

// touch [poll | inject <stat> <x_lo> <y_lo> <xy_hi> | <x_lo> <y_lo> <xy_hi>]
//   no args: probe I2C2 0x20; poll: read F11 packet & tap UI if finger down;
//   inject: fill the QEMU F11 mock packet then poll; numeric: decode + tap.
do_touch:
    mov x0, x19
    bl skip_ws
    mov x20, x0                      // first token ptr
    adr x1, arg_poll
    bl tok_eq
    cbz w0, tp_notpoll
    bl touch_poll
    cbz x0, tp_none
    b tp_poll_print
tp_notpoll:
    mov x0, x20
    adr x1, arg_inject
    bl tok_eq
    cbz w0, tp_numeric
    add x0, x20, #6                  // past "inject"
    sub sp, sp, #16
    bl parse_dec
    cbz w2, tp_inj_bad
    str w0, [sp, #0]                 // status
    mov x0, x1
    bl parse_dec
    cbz w2, tp_inj_bad
    str w0, [sp, #4]                 // x_lo
    mov x0, x1
    bl parse_dec
    cbz w2, tp_inj_bad
    str w0, [sp, #8]                 // y_lo
    mov x0, x1
    bl parse_dec
    cbz w2, tp_inj_bad
    str w0, [sp, #12]                // xy_hi
    ldr w0, [sp, #0]
    ldr w1, [sp, #4]
    ldr w2, [sp, #8]
    ldr w3, [sp, #12]
    add sp, sp, #16
    bl touch_inject
    bl touch_poll
    cbz x0, tp_none
    b tp_poll_print
tp_inj_bad:
    add sp, sp, #16
    b tap_bad
tp_none:
    adr x0, msg_tp_none
    bl uart_puts
    b exec_done
tp_poll_print:
    adr x0, msg_tp_xy
    bl uart_puts
    adrp x9, g_touch_last_x
    add x9, x9, :lo12:g_touch_last_x
    ldr w0, [x9]                     // 32-bit global: w-load zero-extends
    bl uart_putdec
    adr x0, msg_comma
    bl uart_puts
    adrp x9, g_touch_last_y
    add x9, x9, :lo12:g_touch_last_y
    ldr w0, [x9]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    adrp x9, g_touch_last_x
    add x9, x9, :lo12:g_touch_last_x
    ldr w0, [x9]
    adrp x9, g_touch_last_y
    add x9, x9, :lo12:g_touch_last_y
    ldr w1, [x9]
    bl ui_tap
    b exec_done
tp_numeric:
    mov x0, x19
    bl parse_dec
    cbnz w2, 1f
    bl touch_probe
    b exec_done
1:
    mov x20, x0                      // x_lo (or raw x for F11)
    mov x0, x1
    bl parse_dec
    cbz w2, tap_bad
    mov x21, x0                      // y_lo
    mov x0, x1
    bl parse_dec
    mov w22, #0
    cbz w2, 2f
    mov w22, w0                      // xy_hi
2:
    sub sp, sp, #16
    mov w0, #1                       // finger down
    mov w1, w20
    mov w2, w21
    mov w3, w22
    add x4, sp, #0
    add x5, sp, #4
    bl touch_decode_rmi
    ldr w20, [sp, #0]
    ldr w21, [sp, #4]
    add sp, sp, #16
    adr x0, msg_tp_xy
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_comma
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    mov x0, x20
    mov x1, x21
    bl ui_tap
    b exec_done

// i2c scan [<bus 0-4>] — probe a MT6795 I2C bus, print ACKing slaves (#44)
do_i2c:
    mov x0, x19
    bl skip_ws
    mov x20, x0
    adr x1, arg_scan
    bl tok_eq
    cbz w0, i2c_usage
    add x0, x20, #4                  // past "scan"
    bl parse_dec
    mov w21, #2                      // default: touch bus
    cbz w2, 1f
    mov w21, w0
1:
    cmp w21, #4
    b.hi i2c_usage
    mov w0, w21
    bl i2c_scan
    b exec_done
i2c_usage:
    adr x0, msg_i2c_usage
    bl uart_puts
    b exec_done

// battery [check | inject <mv> <status>] — bq24192 charger + battery level (#47)
//   no args: probe I2C2 0x6b, print mV/percent/charge state and fault byte
//   check:   print ok, or warn and power off when <=5% and not charging
//   inject:  QEMU only — set the scripted mV and REG08 status, then print
do_battery:
    mov x0, x19
    bl skip_ws
    mov x20, x0
    adr x1, arg_inject
    bl tok_eq
    cbnz w0, bat_inject
    mov x0, x20
    adr x1, arg_check
    bl tok_eq
    cbnz w0, bat_check

bat_show:
    bl charger_probe
    cbz x0, 1f
    adr x0, msg_bat_absent
    bl uart_puts
    b exec_done
1:
    bl charger_status
    mov x21, x0
    tbnz x21, #63, bat_err
    bl battery_mv
    tbnz x0, #63, bat_nomv
    mov w22, w0
    bl battery_pct
    mov w23, w0
    adr x0, msg_bat_mv
    bl uart_puts
    mov x0, x22
    bl uart_putdec
    adr x0, msg_bat_pct
    bl uart_puts
    mov x0, x23
    bl uart_putdec
    b bat_state_line
bat_nomv:
    adr x0, msg_bat_unknown
    bl uart_puts
bat_state_line:
    mov w0, w21
    bl bat_state_print
    bl charger_fault
    mov x21, x0
    tbnz x21, #63, bat_err
    adr x0, msg_bat_fault
    bl uart_puts
    mov x0, x21
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

bat_inject:
#ifndef PLATFORM_MT6795
    add x0, x20, #6                  // past "inject"
    bl parse_dec
    cbz w2, bat_bad
    sub sp, sp, #16
    str w0, [sp]                     // mv
    mov x0, x1
    bl parse_dec
    cbz w2, 1f
    str w0, [sp, #4]                 // REG08 status
    ldr w9, [sp]
    adrp x10, g_battery_mock_mv
    add x10, x10, :lo12:g_battery_mock_mv
    str w9, [x10]
    ldr w9, [sp, #4]
    adrp x10, g_charger_mock_status
    add x10, x10, :lo12:g_charger_mock_status
    str w9, [x10]
    add sp, sp, #16
    b bat_show
1:
    add sp, sp, #16
    b bat_bad
#else
    b bat_bad
#endif
bat_bad:
    adr x0, msg_bat_usage
    bl uart_puts
    b exec_done

bat_check:
    bl charger_status
    mov x21, x0
    tbnz x21, #63, bat_err
    mov w0, w21
    bl charger_is_charging
    cbnz w0, bat_ok
    bl battery_mv
    tbnz x0, #63, bat_err
    bl battery_pct
    mov w22, w0
    cmp w22, #5
    b.hi bat_ok
    adr x0, msg_bat_low
    bl uart_puts
    mov x0, x22
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b do_poweroff
bat_ok:
    adr x0, msg_bat_ok
    bl uart_puts
    b exec_done
bat_err:
    adr x0, msg_bat_err
    bl uart_puts
    mov x0, x21
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

// bat_state_print(w0 = REG08) — " state=<...>\r\n". Clobbers x22.
bat_state_print:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl charger_state
    mov w22, w0
    adr x0, msg_bat_state
    bl uart_puts
    cmp w22, #0
    b.eq 1f
    cmp w22, #1
    b.eq 2f
    cmp w22, #2
    b.eq 3f
    adr x0, st_discharging
    b 4f
1:
    adr x0, st_noinput
    b 4f
2:
    adr x0, st_charging
    b 4f
3:
    adr x0, st_full
4:
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts
    ldp x29, x30, [sp], #16
    ret

do_mmc:
#ifdef PLATFORM_MT6795
    bl mmc_init
    cbnz x0, 1f
    bl mmc_print_info
    b exec_done
1:
    mov x20, x0
    adr x0, msg_mmc_err
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
#else
    adr x0, msg_stor_qemu
    bl uart_puts
#endif
    b exec_done

do_gpt:
#ifndef PLATFORM_MT6795
    // QEMU: optional hex arg = RAM base of the GPT image served by the
    // MMC stub (hal/mmc_stub_qemu.S). Ignored on MT6795 silicon.
    ldrb w0, [x19]
    cbz w0, 1f
    mov x0, x19
    bl parse_hex
    cbz w2, 1f
    adrp x9, g_mmc_stub_base
    add x9, x9, :lo12:g_mmc_stub_base
    str x0, [x9]
1:
#endif
    b gpt_init_and_list

do_part:
    // `part list [base]` / `part find <name> [base]`; bare `part` lists.
    // [base] is the QEMU stub image address (ignored on MT6795).
    mov x0, x19
    adr x1, arg_find
    bl tok_eq
    cbnz w0, part_find
    ldrb w0, [x19]
    cbz w0, gpt_init_and_list        // bare `part`
    mov x0, x19
    adr x1, arg_list
    bl tok_eq
    cbz w0, part_usage
    mov x0, x19
    bl tok_end
    mov x20, x0                      // past "list"
    mov x0, x20
    bl skip_ws
    mov x20, x0
    ldrb w0, [x20]
    cbz w0, gpt_init_and_list
#ifndef PLATFORM_MT6795
    mov x0, x20
    bl parse_hex
    cbz w2, gpt_init_and_list
    adrp x9, g_mmc_stub_base
    add x9, x9, :lo12:g_mmc_stub_base
    str x0, [x9]
#endif
    b gpt_init_and_list

part_usage:
    adr x0, msg_part_usage
    bl uart_puts
    b exec_done

part_find:
    mov x0, x19
    bl tok_end
    bl skip_ws
    mov x21, x0                      // name ptr
    ldrb w0, [x21]
    cbz w0, part_usage
    mov x22, #0                      // name length
1:
    ldrb w9, [x21, x22]
    cbz w9, 2f
    cmp w9, #0x20
    b.eq 2f
    add x22, x22, #1
    b 1b
2:
    add x20, x21, x22                // past the name
    mov x0, x20
    bl skip_ws
    mov x20, x0
    ldrb w0, [x20]
    cbz w0, part_find_init
#ifndef PLATFORM_MT6795
    mov x0, x20
    bl parse_hex
    cbz w2, part_find_init
    adrp x9, g_mmc_stub_base
    add x9, x9, :lo12:g_mmc_stub_base
    str x0, [x9]
#endif
part_find_init:
    bl mmc_init
    cbnz x0, gpt_err_path
    bl gpt_init
    cbnz x0, gpt_err_path
    mov x0, x21
    mov x1, x22
    bl gpt_find_partition
    cmp x0, #0
    b.lt part_find_err
    mov x23, x0                      // first_lba
    adr x0, msg_part_pre
    bl uart_puts
    mov x24, #0                      // printed chars
    mov x25, x21
1:
    cmp x24, x22
    b.hs 2f
    ldrb w0, [x25], #1
    mov w1, w0                       // uart_putc takes the char in w1
    bl uart_putc
    add x24, x24, #1
    b 1b
2:
    adr x0, msg_part_lba
    bl uart_puts
    mov x0, x23
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

part_find_err:
    mov x20, x0
    adr x0, msg_part_err
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

gpt_init_and_list:
    bl mmc_init
    cbnz x0, gpt_err_path
    bl gpt_init
    cbnz x0, gpt_err_path
    bl gpt_list_partitions
    b exec_done

gpt_err_path:
    mov x20, x0
    adr x0, msg_gpt_err
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_expdb:
    // `expdb [base]`: init the persistent expdb ring (#108), append
    // one INFO record (proves the write path and is visible to the
    // host decoder), then print ring status. [base] is the QEMU RAM
    // image address (ignored on MT6795 silicon), as with `gpt`.
#ifndef PLATFORM_MT6795
    ldrb w0, [x19]
    cbz w0, 1f
    mov x0, x19
    bl parse_hex
    cbz w2, 1f
    adrp x9, g_mmc_stub_base
    add x9, x9, :lo12:g_mmc_stub_base
    str x0, [x9]
1:
#endif
    bl expdb_init
    cmp x0, #0
    b.lt expdb_err_path
    mov x0, #3                       // EXPDB_LVL_INFO
    adr x1, msg_expdb_comp
    adr x2, msg_expdb_event
    bl expdb_log_str
    cmp x0, #0
    b.lt expdb_err_path
    bl expdb_print_info
    b exec_done

do_expdbdump:
    // `expdbdump [base]`: init (re-scan) then print every valid ring
    // record as EXPDBREC hex lines for tools/expdb_decode.py.
#ifndef PLATFORM_MT6795
    ldrb w0, [x19]
    cbz w0, 1f
    mov x0, x19
    bl parse_hex
    cbz w2, 1f
    adrp x9, g_mmc_stub_base
    add x9, x9, :lo12:g_mmc_stub_base
    str x0, [x9]
1:
#endif
    bl expdb_init
    cmp x0, #0
    b.lt expdb_err_path
    bl expdb_dump_hex
    mov x20, x0                      // records dumped
    adr x0, msg_expdb_dump_done
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

expdb_err_path:
    mov x20, x0
    adr x0, msg_expdb_err
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_stage2:
    mov x0, x19
    bl parse_hex
    cbz w2, tap_bad
    mov x20, x0                      // blob_addr
    mov x0, x1
    bl parse_hex
    cbz w2, tap_bad
    mov x1, x0                       // blob_len
    mov x0, x20
    movz x2, #0x4620, lsl #16        // S2_LOAD_ADDR (0x46200000)
    bl stage2_validate_and_load
    cmp x0, #0
    b.lt 1f
    mov x20, x0
    adr x0, msg_s2_ok
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_crlf
    bl uart_puts
    b exec_done
1:
    neg x20, x0
    adr x0, msg_s2_err
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_s2_fb
    bl uart_puts
    b exec_done

do_unknown:
    adr x0, msg_unknown
    bl uart_puts
    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

exec_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// str_eq(x0, x1) -> w0 = 1 if both NUL-terminated strings are equal.
// Clobbers x2/x3.
// ------------------------------------------------------------
.type str_eq, @function
str_eq:
1:
    ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbz w2, 3f
    b 1b
2:
    mov w0, #0
    ret
3:
    mov w0, #1
    ret

// ------------------------------------------------------------
// tok_eq(x0 = ptr, x1 = word) -> w0 = 1 if the first space/NUL-delimited
// token at ptr equals the NUL-terminated word. Clobbers w2/w3.
// ------------------------------------------------------------
.type tok_eq, @function
tok_eq:
1:
    ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cbz w3, 4f                       // word exhausted: ptr char must delimit
    cmp w2, w3
    b.ne 3f
    b 1b
4:
    cbz w2, 5f
    cmp w2, #0x20
    b.ne 3f
5:
    mov w0, #1
    ret
3:
    mov w0, #0
    ret

// ------------------------------------------------------------
// tok_end(x0 = ptr) -> x0 = ptr to the first space/NUL at/after ptr.
// Clobbers w2.
// ------------------------------------------------------------
.type tok_end, @function
tok_end:
1:
    ldrb w2, [x0]
    cbz w2, 2f
    cmp w2, #0x20
    b.eq 2f
    add x0, x0, #1
    b 1b
2:
    ret

// ------------------------------------------------------------
// parse_hex(x0 = string) -> x0 = value, x1 = next pointer, w2 = 1 ok / 0 bad.
// Skips leading spaces and an optional 0x/0X prefix; stops at NUL or space.
// ------------------------------------------------------------
.type parse_hex, @function
parse_hex:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

1:                                   // skip leading spaces
    ldrb w3, [x0]
    cmp w3, #0x20
    b.ne 2f
    add x0, x0, #1
    b 1b
2:                                   // optional 0x / 0X
    cmp w3, #'0'
    b.ne 3f
    ldrb w4, [x0, #1]
    orr w4, w4, #0x20
    cmp w4, #'x'
    b.ne 3f
    add x0, x0, #2
3:
    mov x9, #0                       // value
    mov w10, #0                      // saw a digit
5:
    ldrb w3, [x0]
    cbz w3, 6f
    cmp w3, #0x20
    b.eq 6f
    cmp w3, #'0'
    b.lt 7f
    cmp w3, #'9'
    b.le 8f
    orr w11, w3, #0x20               // fold A-F to a-f
    cmp w11, #'a'
    b.lt 7f
    cmp w11, #'f'
    b.gt 7f
    sub w3, w11, #('a' - 10)
    b 9f
8:
    sub w3, w3, #'0'
9:
    lsl x9, x9, #4
    add x9, x9, x3
    mov w10, #1
    add x0, x0, #1
    b 5b
6:
    mov x1, x0                       // next pointer
    mov w2, w10
    mov x0, x9
    ldp x29, x30, [sp], #16
    ret
7:
    mov x1, x0
    mov w2, #0
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// debug_guard -> w0 = 1 (and a message printed) if peek/poke are disabled.
// ------------------------------------------------------------
.type debug_guard, @function
debug_guard:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x9, g_shell_debug
    add x9, x9, :lo12:g_shell_debug
    ldr x9, [x9]
    cbnz x9, 1f
    adr x0, msg_debug_off
    bl uart_puts
    mov w0, #1
    ldp x29, x30, [sp], #16
    ret
1:
    mov w0, #0
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_banner:
    .asciz "\r\nAINAOS shell v0.1\r\nType 'help' for commands.\r\n"
msg_prompt:
    .asciz "AINAOS> "
msg_crlf:
    .asciz "\r\n"
msg_unknown:
    .asciz "unknown command: "
msg_help:
    .asciz "commands:\r\n" \
           "  help              this text\r\n" \
           "  echo <text>       print text\r\n" \
           "  history           previous commands\r\n" \
           "  uptime            ms since boot and ticks\r\n" \
           "  tasks             task table (state, stack usage)\r\n" \
           "  irq               interrupt count\r\n" \
           "  mem               bss start/end addresses\r\n" \
           "  peek <hex>        read 64-bit word (guarded)\r\n" \
           "  poke <hex> <hex>  write 64-bit word (guarded)\r\n" \
           "  debug [on|off]    enable/disable peek and poke\r\n" \
           "  ui [hex]          render Slab-Metro dashboard\r\n" \
           "  llm [prompt]      run resident NEON LLM inference\r\n" \
           "  llm bench [n]     benchmark tok/s, n tokens (default 32)\r\n" \
           "  cap [id]          list or invoke capability registry\r\n" \
           "  tap <x> <y>       simulate touch hit-test on UI\r\n" \
           "  screen <mode>     home | start | diagnostics | lock | harness | console | demo\r\n" \
           "  harness           jump to Diagnostics dashboard (screen 0)\r\n" \
           "  drawer <tab>      core | capture | tools | system\r\n" \
           "  focus <0..11>     move WP7 tile focus ring\r\n" \
           "  kpd [m [ms]]      MT6795 keypad status or debounced test\r\n" \
           "  touch [poll|inject ...|x y [hi]]  Synaptics I2C2 probe/poll/decode\r\n" \
           "  i2c scan [bus]    scan MT6795 I2C bus 0..4 for ACKing slaves\r\n" \
           "  battery [check]   charger status, battery %, low-battery shutdown\r\n" \
           "  mmc               init MSDC0 eMMC and print CID/CSD/capacity\r\n" \
           "  gpt               parse GPT header and list partitions\r\n" \
           "  part list         list GPT partitions\r\n" \
           "  part find <name>  print a partition's first LBA\r\n" \
           "  expdb [base]      init expdb ring, log event, print status\r\n" \
           "  expdbdump [base]  dump valid expdb records as EXPDBREC hex\r\n" \
           "  stage2 <hex> <n>  validate CRC32 and stage payload\r\n" \
           "  panic             take a synchronous fault\r\n" \
           "  reboot            PSCI SYSTEM_RESET (TOPRGU fallback)\r\n" \
           "  poweroff          PSCI SYSTEM_OFF (TOPRGU reset fallback)\r\n"
cmd_help:     .asciz "help"
cmd_echo:     .asciz "echo"
cmd_history:  .asciz "history"
cmd_debug:    .asciz "debug"
cmd_uptime:   .asciz "uptime"
cmd_tasks:    .asciz "tasks"
cmd_irq:      .asciz "irq"
cmd_mem:      .asciz "mem"
cmd_peek:     .asciz "peek"
cmd_poke:     .asciz "poke"
cmd_panic:    .asciz "panic"
cmd_reboot:   .asciz "reboot"
cmd_poweroff: .asciz "poweroff"
arg_fallback: .asciz "--fallback"
cmd_ui:       .asciz "ui"
cmd_llm:      .asciz "llm"
cmd_cap:      .asciz "cap"
cmd_tap:      .asciz "tap"
cmd_screen:   .asciz "screen"
cmd_drawer:   .asciz "drawer"
cmd_focus:    .asciz "focus"
cmd_kpd:      .asciz "kpd"
cmd_touch:    .asciz "touch"
cmd_harness:  .asciz "harness"
cmd_i2c:      .asciz "i2c"
cmd_battery:  .asciz "battery"
cmd_mmc:      .asciz "mmc"
cmd_gpt:      .asciz "gpt"
cmd_part:     .asciz "part"
cmd_expdb:    .asciz "expdb"
cmd_expdbdump: .asciz "expdbdump"
cmd_stage2:   .asciz "stage2"
arg_llm_def:  .asciz "status"
arg_home:     .asciz "home"
arg_lock:     .asciz "lock"
arg_harness:  .asciz "harness"
arg_console:  .asciz "console"
arg_demo:     .asciz "demo"
arg_start:    .asciz "start"
arg_diag:     .asciz "diagnostics"
arg_scan:     .asciz "scan"
arg_check:    .asciz "check"
arg_poll:     .asciz "poll"
arg_inject:   .asciz "inject"
arg_core:     .asciz "core"
arg_capture:  .asciz "capture"
arg_tools:    .asciz "tools"
arg_system:   .asciz "system"
arg_on:       .asciz "on"
arg_off:      .asciz "off"
arg_list:     .asciz "list"
arg_find:     .asciz "find"
msg_uptime:   .asciz "uptime: "
msg_ticks:    .asciz " ms ticks="
msg_irq:      .asciz "irq: "
msg_mem:      .asciz "mem: bss_start=0x"
msg_mem_bss:  .asciz " bss_end=0x"
msg_badhex:   .asciz "bad hex\r\n"
msg_peek:     .asciz "peek 0x"
msg_eq:       .asciz " = 0x"
msg_poke:     .asciz "poke status="
msg_erase:    .asciz "\r\033[K"
msg_hist_hdr: .asciz "history:\r\n"
msg_hist_sep: .asciz "  "
msg_hist_sep2: .asciz "  "
msg_debug:    .asciz "debug: "
msg_debug_off: .asciz "peek/poke disabled (debug off)\r\n"
msg_panic:    .asciz "panic: taking a synchronous fault\r\n"
msg_reboot:   .asciz "reboot: PSCI SYSTEM_RESET\r\n"
msg_reboot_fail:
    .asciz "reboot: PSCI refused\r\n"
msg_reboot_fb:
    .asciz "reboot: TOPRGU watchdog reset\r\n"
msg_reboot_fb_ret:
    .asciz "reboot: fallback returned (no reset)\r\n"
msg_poweroff:
    .asciz "poweroff: PSCI SYSTEM_OFF\r\n"
msg_poweroff_fail:
    .asciz "poweroff: PSCI refused\r\n"
msg_poweroff_fb:
    .asciz "poweroff: TOPRGU reset fallback (PMIC off map unknown)\r\n"
msg_poweroff_fb_ret:
    .asciz "poweroff: fallback returned (no reset)\r\n"
msg_ui:
    .asciz "ui: fb=0x"
msg_cap_unk:  .asciz "cap: unknown id\r\n"
msg_tap_hit:  .asciz "tap: hit="
msg_none:     .asciz "none\r\n"
msg_screen_ok: .asciz "screen: "
msg_drawer_ok: .asciz "drawer: "
msg_focus_ok:  .asciz "focus: updated\r\n"
msg_kpd_evt:   .asciz "kpd: evt="
msg_tp_xy:     .asciz "touch: xy="
msg_harness_ok:.asciz "harness: diagnostics\r\n"
msg_tp_none:   .asciz "touch: none\r\n"
msg_i2c_usage: .asciz "usage: i2c scan [<bus 0-4>]\r\n"
msg_bat_mv:      .asciz "battery: mv="
msg_bat_pct:     .asciz " pct="
msg_bat_state:   .asciz " state="
msg_bat_fault:   .asciz "battery: fault=0x"
msg_bat_unknown: .asciz "battery: mv=unknown"
msg_bat_absent:  .asciz "battery: charger absent on I2C2 0x6b\r\n"
msg_bat_ok:      .asciz "battery: ok\r\n"
msg_bat_low:     .asciz "battery: low pct="
msg_bat_err:     .asciz "battery: error=0x"
msg_bat_usage:   .asciz "usage: battery | battery check | battery inject <mv> <status>\r\n"
st_noinput:      .asciz "no-input"
st_charging:     .asciz "charging"
st_full:         .asciz "full"
st_discharging:  .asciz "discharging"
msg_comma:     .asciz ","
msg_stor_qemu: .asciz "storage: MT6795 MSDC0 only (QEMU virt)\r\n"
msg_mmc_err:   .asciz "mmc: init err=0x"
msg_gpt_err:   .asciz "gpt: err=0x"
msg_part_usage: .asciz "usage: part list | part find <name>\r\n"
msg_part_pre:  .asciz "part: "
msg_part_lba:  .asciz " lba="
msg_part_err:  .asciz "part: err=0x"
msg_expdb_err: .asciz "expdb: err=0x"
msg_expdb_comp: .asciz "shell"
msg_expdb_event: .asciz "expdb shell command"
msg_expdb_dump_done: .asciz "expdbdump: records="
msg_s2_ok:     .asciz "stage2: ok entry=0x"
msg_s2_err:    .asciz "stage2: err=-"
msg_s2_fb:     .asciz " fallback\r\n"
