// kernel/shell/shell.S AINAOS interactive shell (issue #26).
//
// Runs as a kernel task (task 1). Input arrives through the UART RX ring
// (hal/uart_hal.S, issue #22); when the ring is empty the task parks in wfi
// and the timer/UART IRQ wakes it. All output is polled UART TX.
//
// Commands: help, echo, history, uptime, tasks, irq, mem, peek, poke, debug,
// panic, reboot, poweroff, clock (#49). peek/poke go through the guarded accessors in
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
#if defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
.balign 8
memcpytest_src:                      // memcpy probe buffers (#158)
    .skip 1040
memcpytest_dst:
    .skip 1040
#endif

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

// Wall-clock state (#49): no RTC in tree (PMIC map unknown), so the
// time-of-day is uptime-based: wall_sod = base_wall + (up - base_up),
// plus the tz offset. `clock set` rebases; defaults (all zero) show
// uptime-since-boot in UTC until set.
.global g_clock_tz_min
g_clock_tz_min:      .skip 8         // signed tz offset, minutes
g_clock_base_up_s:   .skip 8         // uptime s at last `clock set`
g_clock_base_wall_s: .skip 8         // wall seconds-of-day at last set
.global g_clock_alarm_sod
g_clock_alarm_sod:   .skip 8         // alarm seconds-of-day
.global g_clock_alarm_armed
g_clock_alarm_armed: .skip 8         // 0/1
g_clock_prev_sod:    .skip 8         // last sampled sod (alarm crossing)
.global g_clock_prev_valid
g_clock_prev_valid:  .skip 8         // 0/1
.balign 8
g_notes_persist_buf:
    .skip 512                        // persistent notes block (#49): magic+ver+crc+4x32B slots+settings, expdb part block 0
.section .data
.balign 8
.global g_settings_bright
g_settings_bright:   .quad 8         // brightness level index 0..8 (8 = LK default, untouched)
.global g_settings_volume
g_settings_volume:   .quad 8         // volume 0..15 (stored; applied by audio driver when it lands)
.global g_settings_screen_off
g_settings_screen_off: .quad 0       // 0=on, 1=off; saved with Settings in notes block
.section .bss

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

#ifdef SHELL_MARKERS
// Direct-to-frontbuffer stage strip (MT6795 only in practice: QEMU fake FB
// draw is a no-op until `ui` sets a mode). yy=#imm, col=AABBGGRR.
.macro SHELL_MARK yy, col, msglbl
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
#ifndef SHELL_EXPDB_ONLY
    mov x0, #64
    mov x1, #\yy
    mov x2, #1312
    mov x3, #56
    movz w4, #(\col & 0xFFFF)
    movk w4, #((\col >> 16) & 0xFFFF), lsl #16
    bl gui_fb_draw_rect
    bl gui_fb_flush
#endif
    mov x0, #3
    adr x1, msg_shmk_comp
    adr x2, \msglbl
    bl expdb_log_str
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
.endm
#endif

#ifdef UART_MT6795
    bl kpd_init
#ifdef SHELL_MARKERS
    SHELL_MARK 300, 0xFF0000FF, msg_mkA   // A red: shell_run entry (banner printed)
    SHELL_MARK 380, 0xFF00FF00, msg_mkB   // B green: kpd_init done
#endif
#ifndef REGDUMP_BOOT_OFF
    // Boot register snapshot (#40/#58 ground truth): values LK left
    // programmed, printed BEFORE touch_probe so the PDT lines stay
    // newest in the console ring. PERI PDN0_STA (USB0 gate bit10),
    // MIPI TX0 PLL_CON0-3/BG/TOP, DSI0 TIMECON0-3.
    adr x0, msg_rd_peri
    bl uart_puts
    movz x20, #0x3018
    movk x20, #0x1000, lsl #16       // 0x10003018 PERI PDN0_STA
    mov x0, x20
    bl boot_hex32
    adr x0, msg_crlf
    bl uart_puts
    adr x0, msg_rd_tx0
    bl uart_puts
    movz x20, #0x5040
    movk x20, #0x1021, lsl #16       // 0x10215040 TX0+0x40 TOP_CON
    mov x0, x20
    bl boot_hex32
    add x0, x20, #4
    bl boot_hex32                    // +0x44 BG_CON
    add x0, x20, #16
    bl boot_hex32                    // +0x50 PLL_CON0
    adr x0, msg_crlf
    bl uart_puts
    adr x0, msg_rd_tx1
    bl uart_puts
    add x0, x20, #20
    bl boot_hex32                    // +0x54 PLL_CON1
    add x0, x20, #24
    bl boot_hex32                    // +0x58 PLL_CON2
    add x0, x20, #28
    bl boot_hex32                    // +0x5C PLL_CON3
    adr x0, msg_crlf
    bl uart_puts
    adr x0, msg_rd_tim
    bl uart_puts
    movz x20, #0xB110
    movk x20, #0x1401, lsl #16       // 0x1401B110 DSI0 TIMECON0
    mov x0, x20
    bl boot_hex32
    add x0, x20, #4
    bl boot_hex32
    add x0, x20, #8
    bl boot_hex32
    add x0, x20, #12
    bl boot_hex32
    adr x0, msg_crlf
    bl uart_puts
    // GPIO mode[8] @0x10005680: pins 40-44 fields (43=SDA2 bits[11:9],
    // 44=SCL2 bits[14:12]) + I2C2 INTR_STAT/FIFO_STAT leftovers (LK state).
    adr x0, msg_rd_gpio
    bl uart_puts
    movz x20, #0x5680
    movk x20, #0x1000, lsl #16       // 0x10005680 GPIO mode[8]
    mov x0, x20
    bl boot_hex32
    adr x0, msg_rd_i2cs
    bl uart_puts
    movz x20, #0x900C
    movk x20, #0x1100, lsl #16       // 0x1100900C I2C2 INTR_STAT
    mov x0, x20
    bl boot_hex32
    add x0, x20, #0x24
    bl boot_hex32                    // +0x30 FIFO_STAT
    adr x0, msg_crlf
    bl uart_puts
    // PWRAP raw state as LK left it (EN/INIT_DONE2/RDATA/CMD @0x1000D000).
    adr x0, msg_rd_pwrap
    bl uart_puts
    movz x20, #0xD098
    movk x20, #0x1000, lsl #16       // 0x1000D098 WACS2_EN
    mov x0, x20
    bl boot_hex32
    add x0, x20, #4
    bl boot_hex32                    // INIT_DONE2
    add x0, x20, #8
    bl boot_hex32                    // CMD
    add x0, x20, #12
    bl boot_hex32                    // RDATA
    adr x0, msg_crlf
    bl uart_puts
#endif
#ifdef SHELL_MARKERS
    SHELL_MARK 460, 0xFFFF0000, msg_mkC   // C blue: REGDUMP done
#endif
    bl touch_probe
#ifdef SHELL_MARKERS
    SHELL_MARK 540, 0xFF00FFFF, msg_mkD   // D yellow: touch_probe done
#endif
    bl pmic_pwrkey_init                  // #46/#47: PMIC power-key enable
    bl pwm_init                          // #43: save LK backlight duty
    // The LLM daemon is owned by the AI supervisor task (#56,
    // kernel/aisvc.S): shell boot must not spawn or wait on it.
    // Queries resolve the running daemon via llm_wait_daemon.
#ifdef SHELL_MARKERS
    SHELL_MARK 620, 0xFFFF00FF, msg_mkE   // E magenta: boot probe+init done
#endif
#endif
#if defined(PWRKEY_HAL_TEST) && !defined(UART_MT6795)
    bl pmic_pwrkey_init                  // test build: fake PMIC/PWM state
    bl pwm_init
#endif
    bl notes_load                        // #49: restore persisted note slots
    // Apply persisted brightness (#49 settings): idx 8 = LK default (skip).
    adrp x9, g_settings_bright
    add x9, x9, :lo12:g_settings_bright
    ldr x9, [x9]
    cmp x9, #8
    b.hs apply_bright_loaded
    adr x10, pwm_bright_levels
    ldr w0, [x10, x9, lsl #2]
    bl pwm_set_level
apply_bright_loaded:
    adrp x9, g_settings_screen_off
    add x9, x9, :lo12:g_settings_screen_off
    ldr w9, [x9]
    cbz w9, apply_bright_done
    bl screen_power_hw_off
apply_bright_done:
    bl fb_ui_render
#ifdef SHELL_MARKERS
    SHELL_MARK 700, 0xFFFFFF00, msg_mkF   // F cyan: render done, entering readline
#endif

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
    // Idle: always poll the hardware keypad first (MT6795 has no UART cable;
    // keys are its only input). Polling must NOT be gated on g_uart_irq==0:
    // MT6795 boot enables RX IRQ (INTID 123), and the wfi branch below would
    // otherwise starve kpd_poll forever (VolDown LONG did nothing on HW).
    // With RX IRQs routed, sleep until the handler fills the ring or the
    // timer tick wakes us to re-poll the keypad.
#ifdef UART_MT6795
    bl kpd_poll
    cbz x0, 1f
    adrp x9, g_win_pid                  // windowed app owns the screen (#56):
    add x9, x9, :lo12:g_win_pid         // LONG closes it, other keys ignored
    ldr w10, [x9]
    cbz w10, 3f
    cmp x0, #4                          // KPD_EVT_LONG
    b.ne rl_loop
    bl win_close
    b rl_loop
3:
    bl kpd_dispatch_event
    b rl_loop
1:
    bl win_poll                         // reap an exited windowed app (#56)
    // Physical touch: poll DSX F11; on the down edge tap the UI once
    // (g_touch_prev_down suppresses repeats while held). touch_poll
    // returns 0 when the probe found no F11, so this is inert then.
    bl touch_poll
    cbz x0, tp_idle_up
    adrp x9, g_touch_prev_down
    add x9, x9, :lo12:g_touch_prev_down
    ldr w10, [x9]
    cbnz w10, tp_idle_done              // finger still held: skip tap, keep prev
    mov w10, #1
    str w10, [x9]
    adrp x9, g_touch_last_x
    add x9, x9, :lo12:g_touch_last_x
    ldr w0, [x9]
    adrp x9, g_touch_last_y
    add x9, x9, :lo12:g_touch_last_y
    ldr w1, [x9]
    mov x21, x0                      // stash coords (route preserves x21/x22)
    mov x22, x1
    bl win_touch_route                  // #56: windowed app consumes/queues
    cbnz x0, rl_loop
    mov x0, x21
    mov x1, x22
    bl ui_tap
    b rl_loop
tp_idle_up:
    bl win_touch_up                     // #56: release a routed down, if any
    adrp x9, g_touch_prev_down
    add x9, x9, :lo12:g_touch_prev_down
    str wzr, [x9]
tp_idle_done:                           // fall through to the wfi wait below
    bl task_yield                       // let a windowed EL0 app run (#56);
                                        // falls back to idle wfi when none ready
#endif
    bl win_poll                         // reap an exited windowed app (#56)
    bl task_yield                       // let EL0 tasks run while idle; falls
                                        // back to the idle task's wfi if none ready
    bl usb_cdc_service                  // #58: EP0 pump + CDC<->shell bridge
                                        // (no-op until usb_boot_init enables it)
#if defined(UART_MT6795) || defined(PWRKEY_HAL_TEST)
    bl pmic_pwrkey_poll_service          // #46/#47: blank toggle + long-press
    cbz x0, 1f
    bl screen_power_sync                 // persist only power-key toggles
1:
#endif
    bl win_poll                         // reap an exited windowed app (#56)
    bl task_yield                       // let EL0 tasks run while idle; falls
                                        // back to the idle task's wfi if none ready
    adrp x9, g_uart_irq
    add x9, x9, :lo12:g_uart_irq
    ldr x9, [x9]
    cbnz x9, rl_wfi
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
    bl clock_check_alarm             // #49: fire alarm banner on crossing
    // #46/#47: long-press poweroff request (set by the idle poll).
    adrp x9, g_pwrkey_poweroff_req
    add x9, x9, :lo12:g_pwrkey_poweroff_req
    ldrb w9, [x9]
    cbz w9, 1f
    strb wzr, [x9]
    adr x0, msg_pwrkey_poweroff
    bl uart_puts
    adr x19, str_empty
    b do_poweroff
1:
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
    adr x1, cmd_note
    bl str_eq
    cbnz w0, do_note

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
    adr x1, cmd_clock
    bl str_eq
    cbnz w0, do_clock

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_pwrkey
    bl str_eq
    cbnz w0, do_pwrkey

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_aimem
    bl str_eq
    cbnz w0, do_aimem

#if defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_memwipe
    bl str_eq
    cbnz w0, do_memwipe
#endif

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_usbtest
    bl str_eq
    cbnz w0, do_usbtest

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_ledtest
    bl str_eq
    cbnz w0, do_ledtest

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_captest
    bl str_eq
    cbnz w0, do_captest

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_fonttest
    bl str_eq
    cbnz w0, do_fonttest

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_utf8test
    bl str_eq
    cbnz w0, do_utf8test

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_wraptest
    bl str_eq
    cbnz w0, do_wraptest

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_truncatetest
    bl str_eq
    cbnz w0, do_truncatetest

#if defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_memcpytest
    bl str_eq
    cbnz w0, do_memcpytest
#endif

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

    adrp x0, shell_cmd
    add x0, x0, :lo12:shell_cmd
    adr x1, cmd_proc
    bl str_eq
    cbnz w0, do_proc

    b do_unknown

do_help:
    adr x0, msg_help
    bl uart_puts
    b exec_done

// `proc [name]`: /proc-style diagnostics front-end (#181).
do_proc:
    mov x0, x19
    bl skip_ws
    mov x20, x0
    ldrb w9, [x20]
    cbz w9, do_proc_list

    mov x0, x20
    adr x1, proc_meminfo
    bl str_eq
    cbnz w0, do_proc_mem
    mov x0, x20
    adr x1, proc_mem
    bl str_eq
    cbnz w0, do_proc_mem
    mov x0, x20
    adr x1, proc_tasklist
    bl str_eq
    cbnz w0, do_proc_tasks
    mov x0, x20
    adr x1, proc_tasks
    bl str_eq
    cbnz w0, do_proc_tasks
    mov x0, x20
    adr x1, proc_llmstats
    bl str_eq
    cbnz w0, do_proc_llm
    mov x0, x20
    adr x1, proc_battery
    bl str_eq
    cbnz w0, do_proc_bat
    mov x0, x20
    adr x1, proc_uptime
    bl str_eq
    cbnz w0, do_proc_uptimes
    mov x0, x20
    adr x1, proc_expdb
    bl str_eq
    cbnz w0, do_proc_expdb

    adr x0, msg_proc_unknown
    bl uart_puts
    mov x0, x20
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

do_proc_list:
    adr x0, msg_proc_list
    bl uart_puts
    b exec_done
do_proc_mem:
    bl tele_meminfo
    b exec_done
do_proc_tasks:
    bl task_dump
    b exec_done
do_proc_llm:
    bl tele_llmstats
    b exec_done
do_proc_bat:
    adr x19, proc_empty
    b bat_show
do_proc_uptimes:
    bl tele_uptime
    b exec_done
do_proc_expdb:
    adr x19, proc_empty
    b do_expdb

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
    bl tele_uptime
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
    bl tele_meminfo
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
#ifdef PWRKEY_HAL_TEST
    b do_poweroff_fb
#endif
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
    bl platform_poweroff_fallback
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
    // "llm stats": print LLM daemon telemetry from SHM (#181).
    ldrb w9, [x0, #0]
    cmp w9, #'s'
    b.ne llm_stats_no
    ldrb w9, [x0, #1]
    cmp w9, #'t'
    b.ne llm_stats_no
    ldrb w9, [x0, #2]
    cmp w9, #'a'
    b.ne llm_stats_no
    ldrb w9, [x0, #3]
    cmp w9, #'t'
    b.ne llm_stats_no
    ldrb w9, [x0, #4]
    cmp w9, #'s'
    b.ne llm_stats_no
    ldrb w9, [x0, #5]
    cbz w9, llm_stats_go
    cmp w9, #0x20
    b.ne llm_stats_no
llm_stats_go:
    bl tele_llmstats
    b exec_done
llm_stats_no:
#if defined(PLATFORM_MT6795) || defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
    // "llm load <path>": load weights from AINA-FS into the SHM external
    // window (+1MB); daemon selects them per-request when the header
    // magic checks out (#68). Root-level paths only. (Link-gated with
    // the AINA syscalls: ainfs is absent from default QEMU payloads.)
    ldrb w9, [x0, #0]
    cmp w9, #'l'
    b.ne llm_bench_check
    ldrb w9, [x0, #1]
    cmp w9, #'o'
    b.ne llm_bench_check
    ldrb w9, [x0, #2]
    cmp w9, #'a'
    b.ne llm_bench_check
    ldrb w9, [x0, #3]
    cmp w9, #'d'
    b.ne llm_bench_check
    ldrb w9, [x0, #4]
    cbz w9, llm_load_path
    cmp w9, #0x20
    b.ne llm_bench_check
    add x0, x0, #4
    b llm_load_path
#endif
llm_bench_check:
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

#if defined(PLATFORM_MT6795) || defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
// llm_load_path(x0 = ptr just after "load"): read a weights file from
// AINA-FS (root level) into the SHM external window at PA 0x58100000
// (#68). The daemon re-checks the header magic per request and falls
// back to embedded weights when absent/invalid.
llm_load_path:
    bl skip_ws
    mov x20, x0                      // path
    ldrb w9, [x20]
    cbz w9, llm_load_bad
    cmp w9, #'/'
    b.ne 1f
    add x20, x20, #1
1:
    mov x21, #0                      // name len
llm_len_loop:
    cmp x21, #64
    b.hs llm_load_bad
    ldrb w9, [x20, x21]
    cbz w9, llm_len_done
    cmp w9, #'/'
    b.eq llm_load_bad              // root-level only
    add x21, x21, #1
    b llm_len_loop
llm_len_done:
    cbz x21, llm_load_bad
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbz x9, llm_load_nofs
    sub sp, sp, #256                 // inode scratch
    adrp x0, g_fs_root_inode
    add x0, x0, :lo12:g_fs_root_inode
    ldr x0, [x0]
    mov x1, x20
    mov x2, x21
    bl afs_lookup
    cmp x0, #0
    b.lt llm_load_badpop
    mov x21, x0                      // inode
    mov x0, x21
    mov x1, sp
    bl afs_read_inode
    cbnz x0, llm_load_badpop
    ldr w9, [sp, #4]                 // file size
    movz w10, #0x70, lsl #16         // 0x700000 cap (SHM ext window)
    cmp w9, w10
    b.hi llm_load_bigpop
    mov x22, #0                      // pos
llm_read_loop:
    mov x0, x21
    mov x1, x22
    movz x2, #0x5810, lsl #16        // SHM ext PA 0x58100000
    add x2, x2, x22
    mov x3, #4096
    bl afs_read_file
    cmp x0, #0
    b.lt llm_load_errpop
    cbz x0, llm_load_done
    add x22, x22, x0
    ldr w9, [sp, #4]
    cmp x22, x9
    b.lo llm_read_loop
llm_load_done:
    movz x9, #0x5810, lsl #16
    ldr w9, [x9, #0x18]
    movz w10, #0x4E41
    movk w10, #0x4149, lsl #16       // "AINA"
    cmp w9, w10
    b.eq llm_load_ok
    adr x0, msg_llm_load_magic
    bl uart_puts
    b llm_load_pop_done
llm_load_ok:
    adr x0, msg_llm_load_ok
    bl uart_puts
    mov x0, x22
    bl uart_putdec
    adr x0, msg_llm_load_bytes
    bl uart_puts
llm_load_pop_done:
    add sp, sp, #256
    b exec_done
llm_load_badpop:
    adr x0, msg_llm_load_bad
    bl uart_puts
    b llm_load_pop_done
llm_load_bigpop:
    adr x0, msg_llm_load_big
    bl uart_puts
    b llm_load_pop_done
llm_load_errpop:
    adr x0, msg_llm_load_err
    bl uart_puts
    b llm_load_pop_done
llm_load_bad:
    adr x0, msg_llm_load_bad
    bl uart_puts
    b exec_done
llm_load_nofs:
    adr x0, msg_llm_load_nofs
    bl uart_puts
    b exec_done
#endif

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

// parse_dec(x0) -> x0 = val, x1 = next ptr, w2 = 1 ok / 0 fail.
// Overflow saturates: w2 = 0 and x0 = -1 (callers checking w2 fail
// cleanly instead of acting on a wrapped value — #141 review).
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
    mov w6, #0                       // overflow flag
    mov x4, #10
1:
    ldrb w5, [x0]
    cmp w5, #'0'
    b.lo 2f
    cmp w5, #'9'
    b.hi 2f
    sub w5, w5, #'0'
    movz x11, #0x9998
    movk x11, #0x9999, lsl #16
    movk x11, #0x9999, lsl #32
    movk x11, #0x1999, lsl #48       // 1844674407370955160 = (2^64-10)/10
    cmp x3, x11
    b.ls 3f
    mov w6, #1
3:
    mul x3, x3, x4
    add x3, x3, x5
    mov w2, #1
    add x0, x0, #1
    b 1b
2:
    mov x1, x0
    cbnz w6, 4f
    mov x0, x3
    ret
4:
    mov w2, #0
    mov x0, #-1
    ret

// ------------------------------------------------------------
// Wall clock (#49). Helpers print to UART and mirror every char
// into the framebuffer console ring (fb_console_putc, exported
// from gui/logic/fb_ui_logic.S) so `clock` output is visible on
// the Diagnostics console as well as serial.
// ------------------------------------------------------------

// clock_uptime_s() -> x0 = uptime seconds
.type clock_uptime_s, @function
clock_uptime_s:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl timer_uptime_ns
    movz x9, #0xCA00
    movk x9, #0x3B9A, lsl #16        // 1_000_000_000
    udiv x0, x0, x9
    ldp x29, x30, [sp], #16
    ret

// clock_now_sod() -> x0 = local seconds-of-day (0..86399)
.global clock_now_sod
.type clock_now_sod, @function
clock_now_sod:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    bl clock_uptime_s                // x0 = up
    mov x19, x0
    adrp x1, g_clock_base_up_s
    add x1, x1, :lo12:g_clock_base_up_s
    ldr x1, [x1]
    sub x19, x19, x1                 // up - base_up
    adrp x1, g_clock_base_wall_s
    add x1, x1, :lo12:g_clock_base_wall_s
    ldr x1, [x1]
    add x19, x19, x1                 // wall total (pre-tz)
    adrp x1, g_clock_tz_min
    add x1, x1, :lo12:g_clock_tz_min
    mov x2, #60
    ldr x1, [x1]
    mul x1, x1, x2
    add x19, x19, x1                 // local total (may be < 0 early)
    movz x1, #0x5180
    movk x1, #1, lsl #16             // 86400
1:
    cmp x19, #0
    b.ge 2f
    add x19, x19, x1
    b 1b
2:
    udiv x2, x19, x1
    msub x0, x2, x1, x19             // total mod 86400
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// clock_putc(w0 = ch) — one char to UART + FB console. uart_putc
// tail-branches to fb_console_putc (uart_putc_done), so the FB mirror
// happens exactly once per char — do NOT call fb_console_putc again
// here or every character doubles in the ring (#49 review). The mirror
// also fires when the UART base is unset (uart_putc_done is reached on
// the cbz path too).
.type clock_putc, @function
clock_putc:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov w19, w0
    mov w1, w19
    bl uart_putc
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// clock_puts(x0 = string) — UART + FB console.
.type clock_puts, @function
clock_puts:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    mov x19, x0
1:
    ldrb w0, [x19], #1
    cbz w0, 2f
    bl clock_putc
    b 1b
2:
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// clock_put2(w0 = 0..99) — two decimal digits.
.type clock_put2, @function
clock_put2:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov w20, w0                      // value
    mov w19, #0                      // tens
1:
    cmp w20, #10
    b.lo 2f
    sub w20, w20, #10
    add w19, w19, #1
    b 1b
2:
    add w19, w19, #'0'
    mov w0, w19
    bl clock_putc
    add w20, w20, #'0'
    mov w0, w20
    bl clock_putc
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// clock_putdec(x0 = unsigned value) — decimal to UART + FB console
// (mirrored counterpart of uart_putdec; the tz print used the UART-only
// variant, leaving the ring line digit-less — #49 review).
.type clock_putdec, @function
clock_putdec:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    sub sp, sp, #32
    mov x19, x0                      // value
    add x20, sp, #32                 // buffer end (digits built backwards)
1:
    mov x10, #10
    udiv x11, x19, x10
    msub x9, x11, x10, x19           // rem = value % 10
    add x9, x9, #'0'
    sub x20, x20, #1
    strb w9, [x20]
    mov x19, x11
    cbnz x19, 1b
2:
    ldrb w0, [x20]
    bl clock_putc
    add x20, x20, #1
    add x9, sp, #32
    cmp x20, x9
    b.ne 2b
    add sp, sp, #32
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// clock_print_hms(x0 = sod) — "HH:MM:SS".
.type clock_print_hms, @function
clock_print_hms:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0                      // sod / remainder working
    movz x9, #3600
    udiv x20, x19, x9                // h
    msub x19, x20, x9, x19           // rem
    mov w0, w20
    bl clock_put2
    mov w0, #':'
    bl clock_putc
    movz x9, #60
    udiv x20, x19, x9                // m
    msub x19, x20, x9, x19           // s
    mov w0, w20
    bl clock_put2
    mov w0, #':'
    bl clock_putc
    mov w0, w19
    bl clock_put2
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// clock_print_hm(x0 = sod) — "HH:MM".
.type clock_print_hm, @function
clock_print_hm:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    movz x9, #3600
    udiv x20, x19, x9                // h
    msub x19, x20, x9, x19           // rem
    mov w0, w20
    bl clock_put2
    mov w0, #':'
    bl clock_putc
    movz x9, #60
    udiv x20, x19, x9                // m
    mov w0, w20
    bl clock_put2
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// clock_word_eq(x0 = args, x1 = word) -> w1 = 1 if args starts with
// word followed by space/NUL; x0 advanced past word + spaces on
// match (x0 is preserved, so the flag goes in w1, not w0).
// Clobbers x2/x3 only (besides x0/x1).
.type clock_word_eq, @function
clock_word_eq:
1:
    ldrb w2, [x1], #1
    cbz w2, 4f                       // word done; x0 at delimiter
    ldrb w3, [x0], #1
    cmp w2, w3
    b.ne 9f
    b 1b
4:
    ldrb w2, [x0]
    cbz w2, 8f                       // end of args: match
    cmp w2, #0x20
    b.ne 9f                          // longer word (e.g. "setx")
    add x0, x0, #1
5:
    ldrb w2, [x0]
    cmp w2, #0x20
    b.ne 8f
    add x0, x0, #1
    b 5b
8:
    mov w1, #1
    ret
9:
    mov w1, #0
    ret

// clock_parse_hms(x0) -> w1=1 ok, x0=sod; parses H:MM:SS.
// clock_parse_hm(x0)  -> w1=1 ok, x0=sod; parses H:MM (SS = 0).
.type clock_parse_hms, @function
clock_parse_hms:
    mov x2, #1                       // require seconds field
    b clock_parse_impl
.type clock_parse_hm, @function
clock_parse_hm:
    mov x2, #0
    b clock_parse_impl
.type clock_parse_impl, @function
clock_parse_impl:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, xzr, [sp, #-16]!
    mov x23, x2                      // require-seconds flag
    mov x19, x0
    mov x0, x19
    bl parse_dec
    cbz w2, cparse_fail
    mov x20, x0                      // h
    ldrb w9, [x1]
    cmp w9, #':'
    b.ne cparse_fail
    add x0, x1, #1
    bl parse_dec
    cbz w2, cparse_fail
    mov x21, x0                      // m
    cbz x23, cparse_have_m
    ldrb w9, [x1]
    cmp w9, #':'
    b.ne cparse_fail
    add x0, x1, #1
    bl parse_dec
    cbz w2, cparse_fail
    mov x22, x0                      // s
    b cparse_validate
cparse_have_m:
    mov x22, #0
cparse_validate:
    cmp x20, #24
    b.hs cparse_fail
    cmp x21, #60
    b.hs cparse_fail
    cmp x22, #60
    b.hs cparse_fail
    movz x9, #3600
    mul x0, x20, x9
    movz x9, #60
    mul x9, x21, x9
    add x0, x0, x9
    add x0, x0, x22
    mov w1, #1
    b cparse_done
cparse_fail:
    mov x0, #0
    mov w1, #0
cparse_done:
    ldp x23, xzr, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// clock [set HH:MM:SS | tz <+/-minutes> | alarm HH:MM | alarm off]
do_clock:
    mov x20, x19                     // args (x19 set by shell_execute)
    mov x0, x20
    bl skip_ws
    ldrb w9, [x0]
    cbz w9, clock_show

    mov x0, x20
    adr x1, arg_clock_set
    bl clock_word_eq
    cbz w1, clock_try_tz
    bl clock_parse_hms
    cbz w1, clock_usage
    mov x19, x0                      // entered sod = new LOCAL time
    bl clock_uptime_s
    adrp x1, g_clock_base_up_s
    add x1, x1, :lo12:g_clock_base_up_s
    str x0, [x1]
    // Stored base is pre-tz: base = sod - tz*60, so clock_now_sod()
    // (which adds tz back) displays the entered local time. Storing
    // the raw sod made `set` off by the tz offset (#49 review).
    adrp x9, g_clock_tz_min
    add x9, x9, :lo12:g_clock_tz_min
    ldr x9, [x9]
    mov x10, #60
    mul x9, x9, x10
    sub x9, x19, x9
    adrp x1, g_clock_base_wall_s
    add x1, x1, :lo12:g_clock_base_wall_s
    str x9, [x1]
    // Invalidate the alarm checker's prev sample: `set` may jump the
    // clock backwards, which must not false-fire via the wrap branch.
    adrp x1, g_clock_prev_valid
    add x1, x1, :lo12:g_clock_prev_valid
    str xzr, [x1]
    adr x0, msg_clock_set
    bl clock_puts
    mov x0, x19
    bl clock_print_hms
    adr x0, msg_crlf
    bl clock_puts
    b exec_done

clock_try_tz:
    mov x0, x20
    adr x1, arg_clock_tz
    bl clock_word_eq
    cbz w1, clock_try_alarm
    mov x19, #0                      // negative flag
    ldrb w9, [x0]
    cmp w9, #'-'
    b.ne clock_tz_sign
    mov x19, #1
    add x0, x0, #1
    b clock_tz_num
clock_tz_sign:
    cmp w9, #'+'
    b.ne clock_tz_num
    add x0, x0, #1
clock_tz_num:
    bl parse_dec
    cbz w2, clock_usage
    cbz x19, clock_tz_clamp
    neg x0, x0
clock_tz_clamp:
    movz x9, #840
    cmp x0, x9
    csel x0, x0, x9, le              // clamp high to +840
    movz x9, #840
    neg x9, x9
    cmn x0, #840
    csel x0, x9, x0, lt              // clamp low to -840
    adrp x1, g_clock_tz_min
    add x1, x1, :lo12:g_clock_tz_min
    str x0, [x1]
    // A tz change jumps local time just like `set` does: resample the
    // alarm checker instead of letting the wrap branch false-fire.
    adrp x1, g_clock_prev_valid
    add x1, x1, :lo12:g_clock_prev_valid
    str xzr, [x1]
    mov x19, x0
    adr x0, msg_clock_tz
    bl clock_puts
    cmp x19, #0
    b.ge clock_tz_print
    mov w0, #'-'
    bl clock_putc
    neg x19, x19
clock_tz_print:
    mov x0, x19
    bl clock_putdec
    adr x0, msg_crlf
    bl clock_puts
    b exec_done

clock_try_alarm:
    mov x0, x20
    adr x1, arg_clock_alarm
    bl clock_word_eq
    cbz w1, clock_usage
    mov x19, x0                      // rest after "alarm"
    mov x0, x19
    adr x1, arg_clock_off
    bl clock_word_eq
    cbnz w1, clock_alarm_off
    mov x0, x19
    bl clock_parse_hm
    cbz w1, clock_usage
    mov x19, x0                      // sod
    adrp x1, g_clock_alarm_sod
    add x1, x1, :lo12:g_clock_alarm_sod
    str x19, [x1]
    adrp x1, g_clock_alarm_armed
    add x1, x1, :lo12:g_clock_alarm_armed
    mov x2, #1
    str x2, [x1]
    // Resample prev on (re-)arm: a stale prev from a previous arming
    // could make an already-passed alarm instant-fire (#49 review).
    adrp x1, g_clock_prev_valid
    add x1, x1, :lo12:g_clock_prev_valid
    str xzr, [x1]
    adr x0, msg_clock_alarm
    bl clock_puts
    mov x0, x19
    bl clock_print_hm
    adr x0, msg_crlf
    bl clock_puts
    b exec_done

clock_alarm_off:
    adrp x1, g_clock_alarm_armed
    add x1, x1, :lo12:g_clock_alarm_armed
    str xzr, [x1]
    adr x0, msg_clock_alarm_off
    bl clock_puts
    b exec_done

clock_show:
    adr x0, msg_clock
    bl clock_puts
    bl clock_now_sod
    bl clock_print_hms
    adr x0, msg_crlf
    bl clock_puts
    b exec_done

clock_usage:
    adr x0, msg_clock_usage
    bl clock_puts
    b exec_done

// pwrkey [inject | release] — PMIC power-key status (#46/#47).
// No args: run one poll service pass (consumes a latched press
// edge, toggling backlight blank) and print state. inject/release
// drive the fake PMIC state in PWRKEY_HAL_TEST builds (QEMU test);
// on hardware they are inert no-ops in the HAL.
do_pwrkey:
    mov x20, x19                     // args
    mov x0, x20
    bl skip_ws
    ldrb w9, [x0]
    cbz w9, pwrkey_status
    mov x0, x20
    adr x1, arg_pwrkey_inject
    bl clock_word_eq
    cbz w1, 1f
    bl pmic_pwrkey_inject
    adr x0, msg_pwrkey_injected
    bl uart_puts
    b exec_done
1:
    mov x0, x20
    adr x1, arg_pwrkey_release
    bl clock_word_eq
    cbz w1, pwrkey_usage
    bl pmic_pwrkey_release
    adr x0, msg_pwrkey_released
    bl uart_puts
    b exec_done
pwrkey_status:
    bl pmic_pwrkey_poll_service      // edge -> blank toggle (if any)
    adr x0, msg_pwrkey_s1
    bl uart_puts
    bl pmic_pwrkey_down
    bl uart_putdec
    adr x0, msg_pwrkey_s2
    bl uart_puts
    bl pwm_is_blank
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b exec_done
pwrkey_usage:
    adr x0, msg_pwrkey_usage
    bl uart_puts
    b exec_done

// aimem [<key> [<value>]] — memory service query/store (#142).
// No args: service pid. One arg: query (prints the stored value or
// "not found"). Two args: store. Backed by the EL0 aimem service
// (user/memsvc.S) over its SHM mailbox; survives service respawn.
do_aimem:
    mov x20, x19                     // args
    mov x0, x20
    bl skip_ws
    ldrb w9, [x0]
    cbz w9, aimem_status
    sub sp, sp, #128                 // key[32] @sp, val[96] @sp+32
    mov x21, sp
    add x22, sp, #32
    mov x23, x0                      // cursor at key
    mov x10, #0
aimem_copy_key:
    ldrb w11, [x23, x10]
    cbz w11, aimem_have_key
    cmp w11, #0x20
    b.eq aimem_have_key
    cmp x10, #31
    b.hs aimem_have_key
    strb w11, [x21, x10]
    add x10, x10, #1
    b aimem_copy_key
aimem_have_key:
    strb wzr, [x21, x10]
    add x23, x23, x10                // cursor at delimiter
    ldrb w11, [x23]
    cbz w11, aimem_query
    cmp w11, #0x20
    b.ne aimem_query
    add x23, x23, #1
aimem_skip_sp:
    ldrb w11, [x23]
    cmp w11, #0x20
    b.ne aimem_have_val
    add x23, x23, #1
    b aimem_skip_sp
aimem_have_val:
    cbz w11, aimem_query             // trailing spaces only
    mov x10, #0
aimem_copy_val:
    ldrb w11, [x23, x10]
    cbz w11, aimem_store
    cmp x10, #95
    b.hs aimem_store
    strb w11, [x22, x10]
    add x10, x10, #1
    b aimem_copy_val
aimem_store:
    strb wzr, [x22, x10]
    mov x0, x21
    mov x1, x22
    bl memsvc_store
    mov w24, w0
    add sp, sp, #128
    cbz w24, aimem_stored_ok
    cmp w24, #2
    b.eq aimem_full
    adr x0, msg_aimem_err
    b aimem_print_done
aimem_stored_ok:
    adr x0, msg_aimem_stored
    b aimem_print_done
aimem_full:
    adr x0, msg_aimem_full
aimem_print_done:
    bl uart_puts
    b exec_done
aimem_query:
    mov x0, x21
    bl memsvc_query
    mov x24, x0
    add sp, sp, #128
    cmn x24, #1
    b.eq aimem_notfound
    adr x0, msg_aimem_valpre
    bl uart_puts
    mov x0, x24
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts
    b exec_done
aimem_notfound:
    adr x0, msg_aimem_notfound
    bl uart_puts
    b exec_done
aimem_status:
    bl memsvc_ensure
    adr x0, msg_aimem_pid
    bl uart_puts
    bl memsvc_pid
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b exec_done

#if defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
// memwipe — TEST ONLY (#142 persistence): simulate cold-reboot SHM
// loss for the memory service. Zeroes the mailbox magic + table,
// clears the load-once flag, and kills the daemon (no yields in
// between, so the supervisor ensure loop cannot interleave a
// relaunch with a half-wiped table; the next aimem access relaunches
// the daemon and reloads /memsvc.bin via memsvc_persist_load).
do_memwipe:
    bl memsvc_pid
    mov x20, x0                        // daemon pid (may be -1)
    movz x9, #0x5880, lsl #16          // MB_PA (0x58800000)
    str wzr, [x9]                      // MB_MAGIC = 0
    add x9, x9, #0x1000                // MB_TABLE
    mov x10, #9216                     // 73728 bytes / 8
    mov x11, xzr
mw_loop:
    cbz x10, mw_cleared
    str x11, [x9], #8
    sub x10, x10, #1
    b mw_loop
mw_cleared:
    adrp x9, g_memsvc_persist_loaded
    add x9, x9, :lo12:g_memsvc_persist_loaded
    str xzr, [x9]                      // allow reload on next ensure
    cmn x20, #1
    b.eq mw_print
    mov x0, x20
    bl task_kill
mw_print:
    adr x0, msg_memwipe_ok
    bl uart_puts
    b exec_done
#endif

// usbtest — run the EP0 + bulk-endpoint + PHY selftests against
// the fake MUSB regfile (USB_EP0_TEST builds only; see
// hal/usb_ep0.S, hal/usb_endpoints.S, hal/usb_phy.S,
// tests/unit/test_usb_ep0.sh).
do_usbtest:
#ifdef USB_EP0_TEST
    bl usb_ep0_selftest
    cbnz x0, usbtest_fail
    bl usb_endpoints_selftest
    cbnz x0, usbtest_fail
    bl usb_phy_selftest
    cbnz x0, usbtest_fail
    bl usb_bc12_selftest
    cbnz x0, usbtest_fail
    bl usb_dma_selftest
    cbnz x0, usbtest_fail
    bl usb_cdc_selftest
    cbnz x0, usbtest_fail
    adr x0, msg_usbtest_pass
    bl uart_puts
    b exec_done
usbtest_fail:
    adr x0, msg_usbtest_fail
    bl uart_puts
    b exec_done
#else
    adr x0, msg_usbtest_skip
    bl uart_puts
    b exec_done
#endif

// ledtest — run the vibrator blink-channel selftest against the
// fake PMIC regfile (LED_HAL_TEST builds only; see hal/led_hal.S,
// tests/unit/test_led.sh).
do_ledtest:
#ifdef LED_HAL_TEST
    bl led_selftest
    cbnz x0, ledtest_fail
    adr x0, msg_ledtest_pass
    bl uart_puts
    b exec_done
ledtest_fail:
    adr x0, msg_ledtest_fail
    bl uart_puts
    b exec_done
#else
    adr x0, msg_ledtest_skip
    bl uart_puts
    b exec_done
#endif

// captest — capability permission-gate selftest (#142). Invokes
// cap_invoke directly per caller class and verifies:
//   SYS.INFO class 0 (shell)  -> handler runs (0)
//   SYS.INFO class 1 (daemon) -> handler runs (ALLOW_ALL policy)
//   APP.DEMO class 1 (daemon) -> -EPERM (NO_DAEMON policy, no handler)
// Side effects: SYS.INFO calls +2, deny counter +1, one expdb record.
// (tests/unit/test_aisvc.sh peeks g_cap_denied to confirm the count.)
do_captest:
    adr x0, captest_id_sys
    mov x1, #0                       // class 0 = shell
    bl cap_invoke
    cbnz x0, captest_fail
    adr x0, captest_id_sys
    mov x1, #1                       // class 1 = daemon action path
    bl cap_invoke
    cbnz x0, captest_fail
    adr x0, captest_id_app
    mov x1, #1                       // daemon must not launch apps
    bl cap_invoke
    cmn x0, #13                      // -EPERM?
    b.ne captest_fail
    adr x0, msg_captest_pass
    bl uart_puts
    b exec_done
captest_fail:
    adr x0, msg_captest_fail
    bl uart_puts
    b exec_done

// fonttest — asm TTF rasterizer probe (#125 font replacement): renders
// 'A' at 48px and '8' at 176px via fb_ttf_render and prints metrics +
// alpha CRC32 per case. Expected lines are pinned in
// tests/unit/test_font_ttf.sh against the libschrift C reference
// (same subset font, -ffp-contract=off).
do_fonttest:
    mov w0, #'A'
    mov w1, #48
    bl ft_one
    cbnz x0, fonttest_fail
    mov w0, #'8'
    mov w1, #176
    bl ft_one
    cbnz x0, fonttest_fail
    mov w0, #'2'
    mov w1, #117
    bl ft_one
    cbnz x0, fonttest_fail
    // kern probe (#151): fb_ttf_kern('A','V',48) milli-px, signed print.
    mov w0, #'A'
    bl fb_ttf_lookup
    str x0, [sp, #-16]!              // left glyph
    mov w0, #'V'
    bl fb_ttf_lookup
    mov w1, w0                      // right glyph
    ldr x0, [sp], #16               // left glyph
    mov w2, #48
    bl fb_ttf_kern                  // d0 = kern px (-140u * 48/2048 = -3.28125)
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x19, d0                  // milli-px (-3281 expected)
    adr x0, msg_ft_kern
    bl uart_puts
    cmp x19, #0
    b.ge 1f
    mov w1, #45                     // '-'
    bl uart_putc
    neg x19, x19
1:
    mov x0, x19
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    cmp x19, #0
    b.ge 1f
    mov w1, #45
    bl uart_putc
    neg x19, x19
1:
    mov x0, x19
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    // measure probes (#150): widths for corpus at AA size 48
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    adrp x19, measure_table
    add x19, x19, :lo12:measure_table
    mov w20, wzr
mz_loop:
    cmp w20, #6
    b.hs mz_lh
    ldr x0, [x19], #8
    mov w1, #48
    bl fb_text_width_aa
    mov x21, x0
    adr x0, msg_mz
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_mz_eq
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    add w20, w20, #1
    b mz_loop
mz_lh:
    mov w0, #48
    bl fb_line_height_aa
    mov x21, x0
    adr x0, msg_mz_lh1
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    mov w0, #3
    bl fb_line_height
    mov x21, x0
    adr x0, msg_mz_lh2
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    adrp x0, measure_str0
    add x0, x0, :lo12:measure_str0
    mov w1, #3
    bl fb_text_width
    mov x21, x0
    adr x0, msg_mz_cw
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    adr x0, msg_fonttest_pass
    bl uart_puts
    b exec_done
fonttest_fail:
    adr x0, msg_fonttest_fail
    bl uart_puts
    b exec_done

// ft_one(w0 = codepoint, w1 = px) -> x0 = 0 ok / -1 fail (prints line)
.type ft_one, @function
ft_one:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov w19, w0                      // cp
    mov w20, w1                      // px
    adrp x9, g_ttf_badlines
    add x9, x9, :lo12:g_ttf_badlines
    str wzr, [x9]                    // bad-line counter = 0
    mov w0, w19
    bl fb_ttf_lookup
    cmn x0, #1
    b.ne ft_lk_ok
    adr x0, msg_ft_fail_lk
    bl uart_puts
    b ft_fail
ft_lk_ok:
    mov w21, w0                      // glyph
    adrp x2, ttf_img
    add x2, x2, :lo12:ttf_img
    mov x3, #(256 * 256)
    mov w0, w19
    mov w1, w20
    bl fb_ttf_render
    cmn x0, #1
    b.ne ft_rd_ok
    adr x0, msg_ft_fail_rd
    bl uart_puts
    b ft_fail
ft_rd_ok:
    adr x0, msg_ft_cp
    bl uart_puts
    mov x0, x19
    bl uart_putdec
    adr x0, msg_ft_px
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_ft_glyph
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_ft_advm
    bl uart_puts
    adrp x9, g_ttf_advance
    add x9, x9, :lo12:g_ttf_advance
    ldr d0, [x9]
    adrp x9, tf_1000
    ldr d1, [x9, :lo12:tf_1000]
    fmul d0, d0, d1
    fcvtzs x0, d0
    bl uart_putdec
    adr x0, msg_ft_w
    bl uart_puts
    adrp x9, g_ttf_w
    add x9, x9, :lo12:g_ttf_w
    ldr w0, [x9]
    bl uart_putdec
    adr x0, msg_ft_h
    bl uart_puts
    adrp x9, g_ttf_h
    add x9, x9, :lo12:g_ttf_h
    ldr w0, [x9]
    bl uart_putdec
    adr x0, msg_ft_b
    bl uart_puts
    adrp x9, g_ttf_bearing
    add x9, x9, :lo12:g_ttf_bearing
    ldr w0, [x9]
    bl uart_putdec
    adr x0, msg_ft_top
    bl uart_puts
    adrp x9, g_ttf_top
    add x9, x9, :lo12:g_ttf_top
    ldr w0, [x9]
    bl uart_putdec
    adr x0, msg_ft_crc
    bl uart_puts
    adrp x9, g_ttf_w
    add x9, x9, :lo12:g_ttf_w
    ldr w23, [x9]
    adrp x9, g_ttf_h
    add x9, x9, :lo12:g_ttf_h
    ldr w24, [x9]
    mul x23, x23, x24
    mov x0, #-1
    adrp x1, ttf_img
    add x1, x1, :lo12:ttf_img
    mov x2, x23
    bl gpt_crc32
    mvn w0, w0
    bl uart_puthex_min
    adr x0, msg_ft_bad
    bl uart_puts
    adrp x9, g_ttf_badlines
    add x9, x9, :lo12:g_ttf_badlines
    ldr w0, [x9]
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    mov x0, xzr
    b ft_ret
ft_fail:
    mov x0, #-1
ft_ret:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

#if defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
// memcpytest — memcpy size/alignment probe (#158): for each
// (len, soff, doff) case: poison dst with 0xA5, copy src[soff..] to
// dst[doff..], verify bytes, return==dst, and poison head/tail
// untouched. Prints "memcpytest: PASS" or a FAIL detail line.
.type do_memcpytest, @function
do_memcpytest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    adrp x19, memcpytest_src
    add x19, x19, :lo12:memcpytest_src
    adrp x20, memcpytest_dst
    add x20, x20, :lo12:memcpytest_dst
    mov x9, xzr                      // fill src: byte[i] = i*37+11
mt_fill:
    cmp x9, #1040
    b.hs mt_filled
    mov x10, x9
    mov x11, #37
    mul x10, x10, x11
    add x10, x10, #11
    strb w10, [x19, x9]
    add x9, x9, #1
    b mt_fill
mt_filled:
    adrp x21, memcpytest_cases
    add x21, x21, :lo12:memcpytest_cases
    mov w22, wzr                     // case idx
mt_case:
    cmp w22, #24
    b.hs mt_pass
    ldr w23, [x21, #0]               // len
    ldr w24, [x21, #4]               // soff
    ldr w25, [x21, #8]               // doff
    add x21, x21, #12
    add w22, w22, #1
    mov x9, xzr                      // poison dst 0xA5
mt_poison:
    cmp x9, #1040
    b.hs mt_poisoned
    mov w10, #0xA5
    strb w10, [x20, x9]
    add x9, x9, #1
    b mt_poison
mt_poisoned:
    add x0, x20, x25                 // dst
    add x1, x19, x24                 // src
    mov x2, x23                      // len
    mov x26, x0                      // expected return
    bl memcpy
    cmp x0, x26
    b.ne mt_fail_ret
    mov x9, xzr                      // verify copied bytes
mt_verify:
    cmp x9, x23
    b.hs mt_vdone
    add x10, x24, x9
    ldrb w11, [x19, x10]
    add x10, x25, x9
    ldrb w12, [x20, x10]
    cmp w11, w12
    b.ne mt_fail_data
    add x9, x9, #1
    b mt_verify
mt_vdone:
    add x9, x25, x23                 // tail byte must stay poisoned
    cmp x9, #1040
    b.hs mt_headchk
    ldrb w11, [x20, x9]
    cmp w11, #0xA5
    b.ne mt_fail_tail
mt_headchk:
    cbz w25, mt_case                 // head byte (doff-1) if doff>0
    sub x9, x25, #1
    ldrb w11, [x20, x9]
    cmp w11, #0xA5
    b.ne mt_fail_tail
    b mt_case
mt_fail_ret:
    mov w27, #1
    b mt_fail_print
mt_fail_data:
    mov w27, #2
    b mt_fail_print
mt_fail_tail:
    mov w27, #3
mt_fail_print:
    adr x0, msg_mt_fail
    bl uart_puts
    mov x0, x27
    bl uart_putdec
    adr x0, msg_mt_len
    bl uart_puts
    mov x0, x23
    bl uart_putdec
    adr x0, msg_mt_soff
    bl uart_puts
    mov x0, x24
    bl uart_putdec
    adr x0, msg_mt_doff
    bl uart_puts
    mov x0, x25
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b mt_pop
mt_pass:
    adr x0, msg_mt_pass
    bl uart_puts
mt_pop:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    b exec_done
#endif

// utf8test — UTF-8 decoder + draw probe (#154): decode table
// (valid/invalid/overlong/truncated) then draw "é" via the UTF-8
// text path and read back a known solid core pixel (fb must be set
// by a prior `ui <addr>`). Prints PASS or FAIL detail.
.type do_utf8test, @function
do_utf8test:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    adrp x19, utf8test_table
    add x19, x19, :lo12:utf8test_table
    mov w20, wzr                     // case idx
ut_case:
    cmp w20, #8
    b.hs ut_draw
    ldr x21, [x19, #0]               // str ptr
    ldr w22, [x19, #8]               // expected cp
    ldr w23, [x19, #12]              // expected advance
    add x19, x19, #16
    add w20, w20, #1
    mov x0, x21
    bl ttf_utf8_decode
    mov w25, w1                      // got cp (w1; w0 holds next-ptr low)
    mov x24, x0
    sub x24, x24, x21                // got advance
    cmp w25, w22
    b.ne ut_fail
    cmp x24, x23
    b.ne ut_fail
    b ut_case
ut_draw:
    mov x0, #100
    mov x1, #100
    adrp x2, utf8_str_e9
    add x2, x2, :lo12:utf8_str_e9
    mov w3, #0xFFFF
    movk w3, #0xFFFF, lsl #16        // fg white
    mov w4, #48                      // size px (em 44)
    bl fb_draw_text_aa
    adrp x9, g_fb_base
    add x9, x9, :lo12:g_fb_base
    ldr x9, [x9]
    cbz x9, ut_fail_draw
    adrp x10, g_fb_stride
    add x10, x10, :lo12:g_fb_stride
    ldr w10, [x10]                   // 32-bit stride global
    mov x11, #123
    mul x11, x11, x10
    add x11, x11, x9
    mov x12, #104
    add x11, x11, x12, lsl #2        // &fb[123][104] (é core, see test)
    ldr w11, [x11]
    mov w12, #0xFFFF
    movk w12, #0xFFFF, lsl #16
    cmp w11, w12
    b.ne ut_fail_draw
    adr x0, msg_ut_pass
    bl uart_puts
    b ut_pop
ut_fail:
    adr x0, msg_ut_fail
    bl uart_puts
    sub w0, w20, #1
    bl uart_putdec
    adr x0, msg_ut_len               // " cp="
    bl uart_puts
    mov x0, x25
    bl uart_putdec
    adr x0, msg_ut_adv
    bl uart_puts
    mov x0, x24
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b ut_pop
ut_fail_draw:
    adr x0, msg_ut_faildraw
    bl uart_puts
ut_pop:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    b exec_done

// wraptest — wrapped-text probe (#152): clears a black region,
// draws 3 corpus strings via fb_draw_text_wrapped_aa (x=100,
// size=48, max_px=200), prints per-case line counts, and scans
// each line band: no white pixel at/after x=304 (overflow), at
// least one white pixel inside (drawn). fb must be set (`ui`).
.type do_wraptest, @function
do_wraptest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    adrp x19, g_fb_base
    add x19, x19, :lo12:g_fb_base
    ldr x19, [x19]
    cbz x19, wt_fail_draw
    adrp x20, g_fb_stride
    add x20, x20, :lo12:g_fb_stride
    ldr w20, [x20]                   // 32-bit stride global
    mov x0, #80
    mov x1, #80
    mov x2, #640
    mov x3, #900
    mov w4, #0xFF00
    movk w4, #0xFF00, lsl #16        // 0xFF000000 black
    bl fb_rect
    adrp x21, wraptest_table
    add x21, x21, :lo12:wraptest_table
    mov w22, wzr                     // case idx
wt_case:
    cmp w22, #3
    b.hs wt_pass
    ldr x23, [x21, #0]               // str
    ldr w24, [x21, #8]               // y
    ldr w25, [x21, #12]              // expected lines
    add x21, x21, #20
    mov x0, #100
    mov x1, x24
    mov x2, x23
    mov w3, #0xFFFF
    movk w3, #0xFFFF, lsl #16        // fg white
    mov w4, #48
    mov w5, #200                     // max_px
    bl fb_draw_text_wrapped_aa
    mov x26, x0                      // lines drawn
    adr x0, msg_wt_case
    bl uart_puts
    mov x0, x22
    bl uart_putdec
    adr x0, msg_wt_lines             // " lines="
    bl uart_puts
    mov x0, x26
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    cmp x26, x25
    b.ne wt_lines_fail
    mov w14, #0xFFFF
    movk w14, #0xFFFF, lsl #16       // white
    mov x27, xzr                     // line idx
wt_line:
    cmp x27, x26
    b.hs wt_nextcase
    mov x13, #48
    mul x13, x27, x13
    add x13, x24, x13                // band top y
    mov x28, xzr                     // found-in flag
    mov x15, xzr                     // row rel
wt_row:
    cmp x15, #48
    b.hs wt_rowdone
    add x9, x13, x15
    mul x9, x9, x20
    add x9, x9, x19                  // row ptr
    mov x10, #100
wt_col:
    cmp x10, #364
    b.hs wt_nextrow
    ldr w11, [x9, x10, lsl #2]
    cmp w11, w14
    b.ne wt_colnext
    cmp x10, #304
    b.hs wt_overflow
    mov x28, #1
wt_colnext:
    add x10, x10, #1
    b wt_col
wt_nextrow:
    add x15, x15, #1
    b wt_row
wt_rowdone:
    cbnz x28, wt_lineok
    b wt_empty_fail
wt_lineok:
    add x27, x27, #1
    b wt_line
wt_nextcase:
    add w22, w22, #1
    b wt_case
wt_pass:
    adr x0, msg_wt_pass
    bl uart_puts
    b wt_pop
wt_lines_fail:
    mov w15, #1
    b wt_failprint
wt_overflow:
    mov w15, #2
    b wt_failprint
wt_empty_fail:
    mov w15, #3
    b wt_failprint
wt_failprint:
    adr x0, msg_wt_fail
    bl uart_puts
    mov x0, x22
    bl uart_putdec
    adr x0, msg_wt_stage             // " stage="
    bl uart_puts
    mov x0, x15
    bl uart_putdec
    adr x0, msg_ut_len
    bl uart_puts
    mov x0, x27
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    b wt_pop
wt_fail_draw:
    adr x0, msg_wt_faildraw
    bl uart_puts
wt_pop:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    b exec_done

// truncatetest — text truncation + tab stops probe (#155):
//   trunc0: fb_draw_truncated(pangram, size=48, max_px=200) must
//           return a width in (0, 200]
//   trunc3: rendered pixels stay inside max_px and ellipsis is visible
//   trunc1: width("a\tb") - width("b") must be 8*spacew (one tab
//           stop; pen 0-jump lands on the first multiple), ±8 px
//           floor slack
//   trunc2: width("a\t\tb") - width("a\tb") must also be 8*spacew
//           (second stop), ±8 px
//   trunc4: nonzero-origin tab drawing agrees with measurement;
//           no ellipsis is drawn when the full string fits, and a
//           too-wide ellipsis produces no pixels.
// Prints measured widths; FAILs if any relation is violated.
.type do_truncatetest, @function
do_truncatetest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    adrp x19, g_fb_base
    add x19, x19, :lo12:g_fb_base
    ldr x19, [x19]
    cbz x19, tt_fail_draw

    mov x0, #80
    mov x1, #80
    mov x2, #640
    mov x3, #400
    mov w4, #0xFF00
    movk w4, #0xFF00, lsl #16
    bl fb_rect

    // trunc0: fb_draw_truncated(pangram) width within (0, 200]
    mov x0, #100
    mov x1, #100
    adrp x2, wrap_str0
    add x2, x2, :lo12:wrap_str0
    mov w3, #0xFFFF
    movk w3, #0xFFFF, lsl #16        // white
    mov w4, #48
    mov w5, #200
    bl fb_draw_truncated
    mov x20, x0
    adr x0, msg_tt_case0
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    cbz x20, tt_fail                 // no width drawn
    cmp x20, #200
    b.gt tt_fail                     // exceeds max_px

    // Verify the ellipsis was rasterized in the returned-width suffix.
    adrp x0, tt_ellipsis_str
    add x0, x0, :lo12:tt_ellipsis_str
    mov w1, #48
    bl fb_text_width_aa
    mov x27, x0                      // ellipsis width
    add x10, x20, #100
    sub x10, x10, x27                // suffix start
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w9, [x9]
    mov x11, #80
    mov x15, xzr                     // any changed pixel in suffix
    movz w16, #0xFF00
    movk w16, #0xFF00, lsl #16       // cleared background
tt_ell_row:
    cmp x11, #180
    b.hs tt_ell_done
    mul x12, x11, x9
    add x12, x12, x19
    add x12, x12, x10, lsl #2
    mov x13, x27
tt_ell_col:
    cbz x13, tt_ell_next_row
    ldr w14, [x12], #4
    cmp w14, w16
    cset w17, ne
    orr x15, x15, x17
    subs x13, x13, #1
    b.ne tt_ell_col
tt_ell_next_row:
    add x11, x11, #1
    b tt_ell_row
tt_ell_done:
    cbz x15, tt_fail                 // no ink where the ellipsis should be
    adr x0, msg_tt_case4
    bl uart_puts

    // tabw_approx = 8 * width(" ") at 48
    adrp x0, tt_sp_str
    add x0, x0, :lo12:tt_sp_str
    mov w1, #48
    bl fb_text_width_aa
    lsl x25, x0, #3                  // 8 * spacew (floored spacew)

    // w_b = width("b")
    adrp x0, tt_b_str
    add x0, x0, :lo12:tt_b_str
    mov w1, #48
    bl fb_text_width_aa
    mov x26, x0

    // trunc1: w1 = width("a\tb"); |(w1 - w_b) - tabw| <= 8
    adrp x0, tt_tab_str1
    add x0, x0, :lo12:tt_tab_str1
    mov w1, #48
    bl fb_text_width_aa
    mov x21, x0
    adr x0, msg_tt_case1
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    sub x23, x21, x26                // w1 - w_b
    sub x24, x23, x25                // vs tabw
    cmp x24, #8
    b.gt tt_fail
    cmp x24, #-8
    b.lt tt_fail

    // trunc2: w2 = width("a\t\tb"); |(w2 - w1) - tabw| <= 8
    adrp x0, tt_tab_str2
    add x0, x0, :lo12:tt_tab_str2
    mov w1, #48
    bl fb_text_width_aa
    mov x22, x0
    adr x0, msg_tt_case2
    bl uart_puts
    mov x0, x22
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    sub x23, x22, x21                // w2 - w1
    sub x24, x23, x25
    cmp x24, #8
    b.gt tt_fail
    cmp x24, #-8
    b.lt tt_fail

    // Draw "<TAB>b" at a nonzero origin; the b must begin at the
    // string-relative first tab stop, not the next framebuffer stop.
    mov x0, #50
    mov x1, #280
    adrp x2, tt_tab_start
    add x2, x2, :lo12:tt_tab_start
    mov w3, #0xFFFF
    movk w3, #0xFFFF, lsl #16
    mov w4, #48
    bl fb_draw_text_aa

    adrp x0, tt_tab_start
    add x0, x0, :lo12:tt_tab_start
    mov w1, #48
    bl fb_text_width_aa
    mov x27, x0                      // measured total width
    mov x23, #50
    add x23, x23, x25
    sub x23, x23, #2                 // expected b stem region
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w9, [x9]
    mov x11, #260
    mov x15, #400                    // first ink x after the initial "a"
    movz w16, #0xFF00
    movk w16, #0xFF00, lsl #16
tt_tab_draw_row:
    cmp x11, #360
    b.hs tt_tab_draw_done
    mul x12, x11, x9
    add x12, x12, x19
    add x12, x12, #320              // x = 80
    mov x13, #320                    // through x=399
    mov x17, #80
tt_tab_draw_col:
    cbz x13, tt_tab_draw_next_row
    ldr w14, [x12], #4
    cmp w14, w16
    b.eq tt_tab_draw_no_ink
    cmp x17, x15
    csel x15, x17, x15, lo
tt_tab_draw_no_ink:
    add x17, x17, #1
    subs x13, x13, #1
    b.ne tt_tab_draw_col
tt_tab_draw_next_row:
    add x11, x11, #1
    b tt_tab_draw_row
tt_tab_draw_done:
    cmp x15, #400
    b.hs tt_fail                     // no b glyph was rendered
    cmp x15, x23
    b.lo tt_fail
    sub x24, x15, x23
    cmp x24, #10
    b.hi tt_fail                     // b landed on a framebuffer-relative stop

    // No pixels may extend past the measured string width.
    add x10, x27, #54                // origin 50 + width + 4px
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w9, [x9]
    mov x11, #260
    movz w16, #0xFF00
    movk w16, #0xFF00, lsl #16
tt_tab_bound_row:
    cmp x11, #360
    b.hs tt_tab_bound_done
    mul x12, x11, x9
    add x12, x12, x19
    add x12, x12, x10, lsl #2
    mov x13, #400
    sub x13, x13, x10
tt_tab_bound_col:
    cbz x13, tt_tab_bound_next_row
    ldr w14, [x12], #4
    cmp w14, w16
    b.ne tt_fail
    subs x13, x13, #1
    b.ne tt_tab_bound_col
tt_tab_bound_next_row:
    add x11, x11, #1
    b tt_tab_bound_row
tt_tab_bound_done:
    adr x0, msg_tt_case5
    bl uart_puts

    adr x0, msg_tt_case3
    bl uart_puts

    // A fitting string is drawn without an ellipsis (same width as measure).
    mov x0, #100
    mov x1, #200
    adrp x2, tt_short_str
    add x2, x2, :lo12:tt_short_str
    mov w3, #0xFFFF
    movk w3, #0xFFFF, lsl #16
    mov w4, #48
    mov w5, #200
    bl fb_draw_truncated
    mov x21, x0
    adrp x0, tt_short_str
    add x0, x0, :lo12:tt_short_str
    mov w1, #48
    bl fb_text_width_aa
    cmp x21, x0
    b.ne tt_fail

    // Ellipsis-sized output must not leak pixels beyond the short glyph.
    add x10, x21, #106               // origin 100 + width + 6px
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w9, [x9]
    mov x11, #180
    movz w16, #0xFF00
    movk w16, #0xFF00, lsl #16
tt_short_row:
    cmp x11, #260
    b.hs tt_short_done
    mul x12, x11, x9
    add x12, x12, x19
    add x12, x12, x10, lsl #2
    mov x13, #300
    sub x13, x13, x10
tt_short_col:
    cbz x13, tt_short_next_row
    ldr w14, [x12], #4
    cmp w14, w16
    b.ne tt_fail
    subs x13, x13, #1
    b.ne tt_short_col
tt_short_next_row:
    add x11, x11, #1
    b tt_short_row
tt_short_done:
    adr x0, msg_tt_case6
    bl uart_puts

    // Ellipsis wider than max_px: both API paths return empty/no pixels.
    adrp x27, wrap_str0
    add x27, x27, :lo12:wrap_str0
    mov x0, x27
    add x1, x27, #1
    mov w2, #1
    mov w3, #48
    bl fb_truncate
    cmp x0, x27
    b.ne tt_fail_narrow_ptr
    mov x0, #100
    mov x1, #400
    mov x2, x27
    mov w3, #0xFFFF
    movk w3, #0xFFFF, lsl #16
    mov w4, #48
    mov w5, #1
    bl fb_draw_truncated
    cbnz x0, tt_fail_narrow_draw
    adrp x9, g_fb_stride
    add x9, x9, :lo12:g_fb_stride
    ldr w9, [x9]
    mov x11, #380
    movz w16, #0xFF00
    movk w16, #0xFF00, lsl #16
tt_empty_row:
    cmp x11, #460
    b.hs tt_empty_done
    mul x12, x11, x9
    add x12, x12, x19
    add x12, x12, #400              // x = 100
    mov x13, #200
tt_empty_col:
    cbz x13, tt_empty_next_row
    ldr w14, [x12], #4
    cmp w14, w16
    b.ne tt_fail_narrow_pixels
    subs x13, x13, #1
    b.ne tt_empty_col
tt_empty_next_row:
    add x11, x11, #1
    b tt_empty_row
tt_empty_done:
    adr x0, msg_tt_case7
    bl uart_puts

    adr x0, msg_tt_pass
    bl uart_puts
    b tt_pop

tt_fail:
    adr x0, msg_tt_fail
    bl uart_puts
    b tt_pop

tt_fail_narrow_ptr:
    adr x0, msg_tt_narrow_ptr
    bl uart_puts
    b tt_fail
tt_fail_narrow_draw:
    adr x0, msg_tt_narrow_draw
    bl uart_puts
    b tt_fail
tt_fail_narrow_pixels:
    adr x0, msg_tt_narrow_pixels
    bl uart_puts
    b tt_fail

tt_fail_draw:
    adr x0, msg_tt_faildraw
    bl uart_puts

tt_pop:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    b exec_done

// clock_check_alarm() — #49 alarm check, called at every
// shell_execute entry. Fires "ALARM HH:MM" once when the local
// time crosses the armed alarm (midnight-wrap aware). Preserves
// x0-x2 (shell_execute state).
.type clock_check_alarm, @function
clock_check_alarm:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x0, x1, [sp, #-16]!
    stp x2, xzr, [sp, #-16]!
    adrp x9, g_clock_alarm_armed
    add x9, x9, :lo12:g_clock_alarm_armed
    ldr x9, [x9]
    cbz x9, calarm_done
    bl clock_now_sod                 // x0 = now sod
    mov x19, x0
    adrp x9, g_clock_prev_valid
    add x9, x9, :lo12:g_clock_prev_valid
    ldr x9, [x9]
    cbz x9, calarm_init
    adrp x9, g_clock_prev_sod
    add x9, x9, :lo12:g_clock_prev_sod
    ldr x20, [x9]                    // prev sod
    adrp x9, g_clock_alarm_sod
    add x9, x9, :lo12:g_clock_alarm_sod
    ldr x1, [x9]                     // alarm sod
    cmp x19, x20
    b.ge calarm_nowrap
    // Midnight wrap (now < prev): fire if alarm > prev or <= now.
    cmp x1, x20
    b.gt calarm_fire
    cmp x1, x19
    b.le calarm_fire
    b calarm_update
calarm_nowrap:
    // Fire iff prev < alarm <= now.
    cmp x20, x1
    b.ge calarm_update               // prev >= alarm: already passed
    cmp x1, x19
    b.le calarm_fire
    b calarm_update
calarm_fire:
    adr x0, msg_clock_alarm_fire
    bl clock_puts
    adrp x9, g_clock_alarm_sod
    add x9, x9, :lo12:g_clock_alarm_sod
    ldr x0, [x9]
    bl clock_print_hm
    adr x0, msg_crlf
    bl clock_puts
calarm_update:
    adrp x9, g_clock_prev_sod
    add x9, x9, :lo12:g_clock_prev_sod
    str x19, [x9]
    b calarm_done
calarm_init:
    adrp x9, g_clock_prev_sod
    add x9, x9, :lo12:g_clock_prev_sod
    str x19, [x9]
    adrp x9, g_clock_prev_valid
    add x9, x9, :lo12:g_clock_prev_valid
    mov x10, #1
    str x10, [x9]
calarm_done:
    ldp x2, xzr, [sp], #16
    ldp x0, x1, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

do_cap:
    mov x0, x19
    bl skip_ws
    ldrb w9, [x0]
    cbnz w9, 1f
    bl cap_dump
    b exec_done
1:
    mov x1, #0                       // caller class 0 = shell (#142)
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
    mov x21, x1                      // stash y (route preserves x21)
    bl win_touch_route                  // #56: windowed-app routing first
    cbnz x0, tap_routed
    mov x0, x20
    mov x1, x21
    bl ui_tap
    b tap_print_hit
tap_routed:
    mov x0, #46
tap_print_hit:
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
    mov x20, x0                 // x20 = start of argument word (preserved)
    // NUL-terminate trailing CR/LF so str_eq matches exact words (UART line endings).
    mov x0, x20
   1:
    ldrb w9, [x0]
    cbz w9, 2f
    cmp w9, #0x0D
    beq 2f
    cmp w9, #0x0A
    beq 2f
    add x0, x0, #1
    b 1b
2:
    str wzr, [x0]               // overwrite CR/LF/NUL with NUL (idempotent)
    mov x0, x20
    adr x1, arg_off
    bl str_eq
    cbnz w0, do_screen_off
    mov x0, x20
    adr x1, arg_on
    bl str_eq
    cbnz w0, do_screen_on
    mov x0, x20
    adr x1, arg_home
    bl str_eq
    mov w21, #6                      // Phase 3: home = āinaUI HOME (diagnostics = 0)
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
    adr x1, arg_notes
    bl str_eq
    mov w21, #7
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_calc
    bl str_eq
    mov w21, #8
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_files
    bl str_eq
    mov w21, #9
    cbnz w0, 1f
    mov x0, x20
    adr x1, cmd_clock
    bl str_eq
    mov w21, #10
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_settings
    bl str_eq
    mov w21, #11
    cbnz w0, 1f
    mov x0, x20
    adr x1, arg_diag
    bl str_eq
    mov w21, #0
    cbz w0, tap_bad                     // diag also no match → bad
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

do_screen_off:
    bl screen_power_hw_off
    adrp x9, g_settings_screen_off
    add x9, x9, :lo12:g_settings_screen_off
    mov w10, #1
    str w10, [x9]
    bl notes_save
    adr x0, msg_screen_off
    bl uart_puts
    b exec_done

do_screen_on:
    bl screen_power_hw_on
    adrp x9, g_settings_screen_off
    add x9, x9, :lo12:g_settings_screen_off
    str wzr, [x9]
    bl notes_save
    adr x0, msg_screen_on
    bl uart_puts
    b exec_done

// Hardware helpers used by the screen command and persisted-state restore.
screen_power_hw_off:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
#ifdef UART_MT6795
    bl s6e3ha0_sleep
#endif
    bl pwm_blank
    ldp x29, x30, [sp], #16
    ret

screen_power_hw_on:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
#ifdef UART_MT6795
    bl s6e3ha0_wake
#endif
    adrp x9, g_settings_bright
    add x9, x9, :lo12:g_settings_bright
    ldr x9, [x9]
    adr x10, pwm_bright_levels
    ldr w0, [x10, x9, lsl #2]
    bl pwm_set_level
    ldp x29, x30, [sp], #16
    ret

// Sync button-driven PWM toggles into the same persisted state as screen on/off.
screen_power_sync:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    bl pwm_is_blank
    mov w19, w0
    adrp x9, g_settings_screen_off
    add x9, x9, :lo12:g_settings_screen_off
    ldr w10, [x9]
    cmp w10, w19
    b.eq 1f
    str w19, [x9]
    bl notes_save
1:
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ---- Notes persistence (#49) ---------------------------------------------
// Block layout (512B at expdb partition block 0, before the log ring):
//   +0 "NT01" magic, +4 version=1, +8 crc32(payload), +16..143 slots (4x32B).
// Save on every `note` set; load once at shell bring-up. No expdb
// partition (QEMU stub) => buffer-only (still peekable in tests).
notes_crc32:
    mov w11, #-1
    mov x10, #0
1:
    cmp x10, x1
    b.hs 3f
    ldrb w12, [x0, x10]
    eor w11, w11, w12
    mov w12, #8
2:
    tst w11, #1
    b.eq 4f
    lsr w11, w11, #1
    movz w13, #0x8320
    movk w13, #0xEDB8, lsl #16
    eor w11, w11, w13
    b 5f
4:
    lsr w11, w11, #1
5:
    subs w12, w12, #1
    b.ne 2b
    add x10, x10, #1
    b 1b
3:
    mvn w0, w11
    ret

.global notes_save
.type notes_save, @function
notes_save:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    adrp x20, g_notes_persist_buf
    add x20, x20, :lo12:g_notes_persist_buf
    mov x21, x20
    mov x22, #64
1:
    str xzr, [x21], #8
    subs x22, x22, #1
    b.ne 1b
    movz w9, #0x544E
    movk w9, #0x3130, lsl #16        // "NT01"
    str w9, [x20]
    mov w9, #1
    str w9, [x20, #4]                // version
    adrp x21, g_notes_buf
    add x21, x21, :lo12:g_notes_buf
    add x22, x20, #16
    mov x10, #0
2:
    cmp x10, #128
    b.hs 3f
    ldrb w11, [x21, x10]
    strb w11, [x22, x10]
    add x10, x10, #1
    b 2b
3:
    // Settings words at payload+128 (bright idx, volume).
    adrp x9, g_settings_bright
    add x9, x9, :lo12:g_settings_bright
    ldr x9, [x9]
    str w9, [x20, #144]
    adrp x9, g_settings_volume
    add x9, x9, :lo12:g_settings_volume
    ldr x9, [x9]
    str w9, [x20, #148]
    adrp x9, g_settings_screen_off
    add x9, x9, :lo12:g_settings_screen_off
    ldr w9, [x9]
    str w9, [x20, #152]
    add x0, x20, #16
    mov x1, #144
    bl notes_crc32
    str w0, [x20, #8]
    adrp x9, g_expdb_part_first
    add x9, x9, :lo12:g_expdb_part_first
    ldr x19, [x9]
    cbz x19, 9f                      // no expdb partition: buffer-only
    mov x0, x19
    mov x1, x20
    mov x2, #1
    bl mmc_write_block
9:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

notes_load:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    adrp x9, g_expdb_part_first
    add x9, x9, :lo12:g_expdb_part_first
    ldr x19, [x9]
    cbz x19, notes_load_defaults
    adrp x20, g_notes_persist_buf
    add x20, x20, :lo12:g_notes_persist_buf
    mov x0, x19
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    cmp x0, #1
    b.ne notes_load_defaults
    ldr w9, [x20]
    movz w10, #0x544E
    movk w10, #0x3130, lsl #16
    cmp w9, w10
    b.ne notes_load_defaults
    ldr w9, [x20, #4]
    cmp w9, #1
    b.ne notes_load_defaults
    add x0, x20, #16
    mov x1, #144
    bl notes_crc32
    ldr w9, [x20, #8]
    cmp w9, w0
    b.ne notes_load_defaults
    adrp x21, g_notes_buf
    add x21, x21, :lo12:g_notes_buf
    add x22, x20, #16
    mov x10, #0
2:
    cmp x10, #128
    b.hs 4f
    ldrb w11, [x22, x10]
    strb w11, [x21, x10]
    add x10, x10, #1
    b 2b
4:
    // Settings words (clamped): bright idx 0..8, volume 0..15.
    ldr w9, [x20, #144]
    mov x10, #8
    cmp w9, w10
    csel w9, w9, w10, ls
    adrp x10, g_settings_bright
    add x10, x10, :lo12:g_settings_bright
    str x9, [x10]
    ldr w9, [x20, #148]
    mov x10, #15
    cmp w9, w10
    csel w9, w9, w10, ls
    adrp x10, g_settings_volume
    add x10, x10, :lo12:g_settings_volume
    str x9, [x10]
    ldr w9, [x20, #152]
    cmp w9, #1
    csel w9, w9, wzr, eq
    adrp x10, g_settings_screen_off
    add x10, x10, :lo12:g_settings_screen_off
    str w9, [x10]
    b notes_load_done

notes_load_defaults:
    adrp x9, g_notes_buf
    add x9, x9, :lo12:g_notes_buf
    mov x10, #128
1:
    strb wzr, [x9], #1
    subs x10, x10, #1
    b.ne 1b
    adrp x9, g_settings_bright
    add x9, x9, :lo12:g_settings_bright
    mov x10, #8
    str x10, [x9]
    adrp x9, g_settings_volume
    add x9, x9, :lo12:g_settings_volume
    str x10, [x9]
    adrp x9, g_settings_screen_off
    add x9, x9, :lo12:g_settings_screen_off
    str wzr, [x9]
    bl notes_save

notes_load_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// note <slot 0..3> <text...> — set a Notes slot (max 31 chars) (#49).
do_note:
    mov x0, x19
    bl skip_ws
    bl parse_dec
    cbz w2, note_bad
    cmp x0, #4
    b.hs note_bad
    mov x21, x0                      // slot
    mov x0, x1
    bl skip_ws
    mov x22, x0                      // text ptr
    adrp x9, g_notes_buf
    add x9, x9, :lo12:g_notes_buf
    mov x10, #32
    mul x10, x21, x10
    add x23, x9, x10                 // slot base
    mov w10, #0
1:
    cmp w10, #31
    b.hs 2f
    ldrb w11, [x22], #1
    cbz w11, 2f
    strb w11, [x23, x10]
    add w10, w10, #1
    b 1b
2:
    strb wzr, [x23, x10]
    bl notes_save                    // #49: persist slots across reboot
    adr x0, msg_note_ok
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_crlf
    bl uart_puts
    bl fb_ui_render
    b exec_done
note_bad:
    adr x0, msg_note_bad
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
    bl win_touch_up                     // #56: release a routed down, if any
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
    mov x21, x0                      // stash coords (route preserves x21/x22)
    mov x22, x1
    bl win_touch_route                  // #56: windowed app consumes it
    cbnz x0, exec_done
    mov x0, x21
    mov x1, x22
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
    bl win_touch_route                  // #56: windowed app consumes it
    cbnz x0, exec_done
    mov x0, x20                      // route clobbers x0/x1; x20/x21 preserved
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
    mov x0, x20
    adr x1, arg_raw
    bl tok_eq
    cbnz w0, bat_raw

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

bat_raw:
    add x0, x20, #3                  // past "raw"
    bl parse_dec
    cbz w2, bat_bad
    mov w21, w0
    adrp x9, g_bat_fake_raw
    add x9, x9, :lo12:g_bat_fake_raw
    str w21, [x9]
    adr x0, msg_bat_raw_ok
    bl uart_puts
    mov x0, x21
    bl uart_putdec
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
    mov x0, x19
    adr x1, arg_flush
    bl tok_eq
    cbnz w0, do_mmc_flush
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

#ifdef PLATFORM_MT6795
do_mmc_flush:
    bl mmc_init
    cbnz x0, mmc_flush_error
    bl mmc_flush
    cbnz x0, mmc_flush_error
    adr x0, msg_mmc_flush_ok
    bl uart_puts
    adr x0, msg_crlf
    bl uart_puts
    b exec_done
mmc_flush_error:
    mov x20, x0
    adr x0, msg_mmc_flush_err
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_crlf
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

// boot_hex32(x0 = MMIO addr) — print "xxxxxxxxxxxxxxxx " (16 hex + space).
boot_hex32:
    stp x29, x30, [sp, #-16]!
    stp x19, xzr, [sp, #-16]!
    mov x19, x0
    ldr w0, [x19]
    bl uart_puthex
    mov w1, #' '
    bl uart_putc
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_aimem_err:    .asciz "aimem error\r\n"
msg_aimem_stored: .asciz "aimem stored OK\r\n"
msg_aimem_full:  .asciz "aimem full\r\n"
msg_aimem_valpre: .asciz "aimem value pre\r\n"
msg_aimem_notfound: .asciz "aimem not found\r\n"
msg_aimem_pid:   .asciz "aimem pid\r\n"

msg_shmk_comp: .asciz "shmk"
msg_mkA: .asciz "MKA shell_run+kpd_init done"
msg_mkB: .asciz "MKB pre REGDUMP"
msg_mkC: .asciz "MKC post REGDUMP"
msg_mkD: .asciz "MKD post touch_probe"
msg_mkE: .asciz "MKE post probe+init"
msg_mkF: .asciz "MKF post render, readline"
msg_rd_peri: .asciz "REGDUMP PERI_STA="
msg_rd_tx0:  .asciz "REGDUMP TX0 TOP/BG/CON0: "
msg_rd_tx1:  .asciz "REGDUMP TX0 CON1/2/3: "
msg_rd_tim:  .asciz "REGDUMP TIMECON0-3: "
msg_rd_gpio: .asciz "REGDUMP GPIOMODE8(p43/44): "
msg_rd_i2cs: .asciz "I2C2 STAT/FIFO: "
msg_rd_pwrap: .asciz "REGDUMP PWRAP EN/INIT2/CMD/RDATA: "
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
           "  uptime            ms since boot, ticks, idle time\r\n" \
           "  tasks             task table (state, priority, cpu, stack)\r\n" \
           "  irq               interrupt count\r\n" \
           "  mem               memory diagnostics (MemTotal/Free/Used, buddy, slab)\r\n" \
           "  proc [name]       /proc-style diagnostics: meminfo|tasklist|llmstats|battery|uptime|expdb\r\n" \
           "  peek <hex>        read 64-bit word (guarded)\r\n" \
           "  poke <hex> <hex>  write 64-bit word (guarded)\r\n" \
           "  debug [on|off]    enable/disable peek and poke\r\n" \
           "  ui [hex]          render āinaUI dashboard\r\n" \
           "  llm [prompt]      run resident NEON LLM inference\r\n" \
           "  llm bench [n]     benchmark tok/s, n tokens (default 32)\r\n" \
           "  llm stats         LLM telemetry (tok/s, queue depth, KV cache)\r\n" \
           "  cap [id]          list or invoke capability registry\r\n" \
           "  tap <x> <y>       simulate touch hit-test on UI\r\n" \
           "  screen <mode>     home | start | diagnostics | lock | harness | console | demo | off | on\r\n" \
           "  harness           jump to Diagnostics dashboard (screen 0)\r\n" \
           "  drawer <tab>      core | capture | tools | system\r\n" \
           "  focus <0..11>     move āinaUI tile focus ring\r\n" \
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
           "  poweroff          PSCI SYSTEM_OFF (TOPRGU reset fallback)\r\n" \
           "  clock [set|tz|alarm]  wall clock: show/set time, tz, alarm (#49)\r\n" \
           "  pwrkey [inject|release]  PMIC power button: status/inject (#46)\r\n" \
           "  aimem [key [value]]  AI memory service: status/query/store (#142)\r\n" \
           "  usbtest             EP0 selftest vs fake MUSB regs (test builds, #58)\r\n" \
           "  ledtest             panic blink channel selftest (test builds, #18)\r\n" \
           "  captest             capability permission-gate selftest (#142)\r\n"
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
arg_clock_set:   .asciz "set"
arg_clock_tz:    .asciz "tz"
arg_clock_alarm: .asciz "alarm"
arg_clock_off:   .asciz "off"
arg_pwrkey_inject:  .asciz "inject"
arg_pwrkey_release: .asciz "release"
cmd_ui:       .asciz "ui"
cmd_llm:      .asciz "llm"
cmd_cap:      .asciz "cap"
cmd_tap:      .asciz "tap"
cmd_screen:   .asciz "screen"
cmd_drawer:   .asciz "drawer"
cmd_focus:    .asciz "focus"
cmd_kpd:      .asciz "kpd"
cmd_clock:    .asciz "clock"
cmd_pwrkey:   .asciz "pwrkey"
cmd_aimem:    .asciz "aimem"
#if defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
cmd_memwipe:  .asciz "memwipe"
#endif
cmd_usbtest:  .asciz "usbtest"
cmd_ledtest:  .asciz "ledtest"
cmd_captest:  .asciz "captest"
cmd_fonttest: .asciz "fonttest"
cmd_utf8test: .asciz "utf8test"
cmd_wraptest: .asciz "wraptest"
cmd_truncatetest: .asciz "truncatetest"
#if defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
cmd_memcpytest: .asciz "memcpytest"
#endif
captest_id_sys: .asciz "SYS.INFO"
captest_id_app: .asciz "APP.DEMO"
str_empty:    .asciz ""
cmd_touch:    .asciz "touch"
cmd_harness:  .asciz "harness"
cmd_i2c:      .asciz "i2c"
cmd_battery:  .asciz "battery"
cmd_mmc:      .asciz "mmc"
cmd_gpt:      .asciz "gpt"
cmd_part:     .asciz "part"
cmd_expdb:    .asciz "expdb"
cmd_expdbdump: .asciz "expdbdump"
cmd_proc:     .asciz "proc"
proc_meminfo: .asciz "meminfo"
proc_mem:     .asciz "mem"
proc_tasklist:.asciz "tasklist"
proc_tasks:   .asciz "tasks"
proc_llmstats:.asciz "llmstats"
proc_battery: .asciz "battery"
proc_uptime:  .asciz "uptime"
proc_expdb:   .asciz "expdb"
proc_empty:   .asciz ""
cmd_stage2:   .asciz "stage2"
arg_llm_def:  .asciz "status"
msg_llm_load_ok:    .asciz "llm: loaded "
msg_llm_load_bytes: .asciz " bytes\r\n"
msg_llm_load_bad:   .asciz "usage: llm load <path>\r\n"
msg_llm_load_nofs:  .asciz "llm: load: AINA-FS not mounted\r\n"
msg_llm_load_big:   .asciz "llm: load: file too large for SHM window\r\n"
msg_llm_load_err:   .asciz "llm: load: read error\r\n"
msg_llm_load_magic: .asciz "llm: load: bad weights magic (daemon falls back to embedded)\r\n"
arg_home:     .asciz "home"
arg_lock:     .asciz "lock"
arg_harness:  .asciz "harness"
arg_console:  .asciz "console"
arg_demo:     .asciz "demo"
arg_start:    .asciz "start"
arg_diag:     .asciz "diagnostics"
arg_notes:    .asciz "notes"
arg_calc:     .asciz "calc"
arg_files:    .asciz "files"
cmd_note:     .asciz "note"
arg_scan:     .asciz "scan"
arg_check:    .asciz "check"
arg_poll:     .asciz "poll"
arg_inject:   .asciz "inject"
arg_raw:      .asciz "raw"
arg_settings: .asciz "settings"
pwm_bright_levels:
    .word 0, 128, 256, 384, 512, 640, 768, 896, 1023
arg_core:     .asciz "core"
arg_capture:  .asciz "capture"
arg_tools:    .asciz "tools"
arg_system:   .asciz "system"
arg_on:       .asciz "on"
arg_off:      .asciz "off"
arg_list:     .asciz "list"
arg_find:     .asciz "find"
arg_flush:    .asciz "flush"
msg_uptime:   .asciz "uptime: "
msg_ticks:    .asciz " ms ticks="
msg_irq:      .asciz "irq: "
msg_proc_list: .asciz "proc: meminfo tasklist llmstats battery uptime expdb\r\n"
msg_proc_unknown: .asciz "proc: unknown entry: "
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
msg_usbtest_pass: .asciz "usbtest: PASS\r\n"
msg_ledtest_pass: .asciz "ledtest: PASS\r\n"
msg_ledtest_fail: .asciz "ledtest: FAIL\r\n"
msg_ledtest_skip: .asciz "ledtest: needs LED_HAL_TEST build\r\n"
msg_captest_pass: .asciz "captest: PASS\r\n"
msg_captest_fail: .asciz "captest: FAIL\r\n"
msg_fonttest_pass: .asciz "fonttest: PASS\r\n"
msg_fonttest_fail: .asciz "fonttest: FAIL\r\n"
msg_ft_cp:    .asciz "fonttest cp="
msg_ft_bad:   .asciz " bad="
msg_ft_kern:  .asciz "kern AV@48="
msg_ut_pass:  .asciz "utf8test: PASS\r\n"
msg_ut_fail:  .asciz "utf8test: FAIL case="
msg_ut_faildraw: .asciz "utf8test: FAIL draw\r\n"
msg_ut_len:   .asciz " cp="
msg_wt_case:  .asciz "wrap"
msg_wt_pass:  .asciz "wraptest: PASS\r\n"
msg_wt_fail:  .asciz "wraptest: FAIL case="
msg_wt_faildraw: .asciz "wraptest: FAIL draw\r\n"
msg_wt_lines: .asciz " lines="
msg_wt_stage: .asciz " stage="
msg_tt_case0: .asciz "trunc0 w="
msg_tt_case1: .asciz "trunc1 tabw1 w="
msg_tt_case2: .asciz "trunc2 tabw2 w="
msg_tt_case3: .asciz "trunc3 fits\r\n"
msg_tt_case4: .asciz "trunc4 ellipsis pixels\r\n"
msg_tt_case5: .asciz "trunc5 tab draw aligned\r\n"
msg_tt_case6: .asciz "trunc6 no unnecessary ellipsis\r\n"
msg_tt_case7: .asciz "trunc7 narrow max draws nothing\r\n"
msg_tt_narrow_ptr: .asciz "narrow max pointer mismatch\r\n"
msg_tt_narrow_draw: .asciz "narrow max returned nonzero\r\n"
msg_tt_narrow_pixels: .asciz "narrow max wrote pixels\r\n"
msg_tt_pass:  .asciz "truncatetest: PASS\r\n"
msg_tt_fail:  .asciz "truncatetest: FAIL\r\n"
msg_tt_faildraw: .asciz "truncatetest: FAIL draw\r\n"
tt_sp_str:    .asciz " "
tt_b_str:     .asciz "b"
tt_ellipsis_str: .asciz "..."
tt_short_str: .asciz "a"
tt_tab_str1:  .byte 0x61, 0x09, 0x62, 0
tt_tab_str2:  .byte 0x61, 0x09, 0x09, 0x62, 0
tt_tab_start: .byte 0x09, 0x62, 0
wrap_str0:    .asciz "the quick brown fox jumps over the lazy dog"
wrap_str1:    .asciz "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
wrap_str2:    .byte 0x6F, 0x6E, 0x65, 0x20, 0x74, 0x77, 0x6F, 0x0A
    .byte 0x74, 0x68, 0x72, 0x65, 0x65, 0x20, 0x66, 0x6F
    .byte 0x75, 0x72, 0x20, 0x66, 0x69, 0x76, 0x65, 0x20
    .byte 0x73, 0x69, 0x78, 0
.balign 8
wraptest_table:                      // {ptr, y, exp_lines, pad} (#152)
    .quad wrap_str0
    .word 100, 5, 0
    .quad wrap_str1
    .word 400, 5, 0
    .quad wrap_str2
    .word 700, 3, 0
msg_mz:       .asciz "measure"
msg_mz_eq:    .asciz "="
msg_mz_lh1:   .asciz "lineh aa48="
msg_mz_lh2:   .asciz "lineh classic3="
msg_mz_cw:    .asciz "width classic3 Hello="
measure_str0: .asciz "Hello"
measure_str1: .asciz "AVATo"
measure_str2: .byte 0xC3, 0xA9, 0x63, 0x6F, 0x6C, 0x65, 0
measure_str3: .asciz "mwifi"
measure_str4: .asciz "0123456789"
measure_str5: .byte 0
.balign 8
measure_table:
    .quad measure_str0
    .quad measure_str1
    .quad measure_str2
    .quad measure_str3
    .quad measure_str4
    .quad measure_str5
msg_ut_adv:   .asciz " adv="
utf8_str_a:    .byte 0x41, 0
utf8_str_e9:   .byte 0xC3, 0xA9, 0
utf8_str_e8:   .byte 0xC3, 0xA8, 0
utf8_str_euro: .byte 0xE2, 0x82, 0xAC, 0
utf8_str_emoji:.byte 0xF0, 0x9F, 0x98, 0x80, 0
utf8_str_stray:.byte 0x80, 0
utf8_str_trunc:.byte 0xC3, 0
utf8_str_over: .byte 0xC0, 0xAF, 0
.balign 8
utf8test_table:                      // {ptr, exp_cp, exp_adv} x8 (#154)
    .quad utf8_str_a
    .word 65, 1
    .quad utf8_str_e9
    .word 233, 2
    .quad utf8_str_e8
    .word 232, 2
    .quad utf8_str_euro
    .word 32, 3
    .quad utf8_str_emoji
    .word 32, 4
    .quad utf8_str_stray
    .word 32, 1
    .quad utf8_str_trunc
    .word 32, 1
    .quad utf8_str_over
    .word 32, 1
msg_ft_px:    .asciz " px="
msg_ft_glyph: .asciz " glyph="
msg_ft_advm:  .asciz " advm="
msg_ft_w:     .asciz " w="
msg_ft_h:     .asciz " h="
msg_ft_b:     .asciz " b="
msg_ft_top:   .asciz " top="
msg_ft_crc:   .asciz " crc="
msg_ft_fail_lk: .asciz "fonttest: FAIL_LOOKUP\r\n"
msg_ft_fail_rd: .asciz "fonttest: FAIL_RENDER\r\n"
#if defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
msg_mt_pass:  .asciz "memcpytest: PASS\r\n"
msg_mt_fail:  .asciz "memcpytest: FAIL stage="
msg_mt_len:   .asciz " len="
msg_mt_soff:  .asciz " soff="
msg_mt_doff:  .asciz " doff="
.balign 4
memcpytest_cases:                    // (len, soff, doff) x24 (#158)
    .word 0, 0, 0
    .word 1, 0, 0
    .word 1, 1, 3
    .word 2, 0, 1
    .word 3, 3, 0
    .word 4, 0, 4
    .word 7, 5, 2
    .word 8, 0, 0
    .word 15, 1, 1
    .word 16, 0, 0
    .word 17, 2, 6
    .word 31, 0, 3
    .word 32, 4, 4
    .word 33, 7, 1
    .word 63, 0, 0
    .word 64, 1, 5
    .word 65, 3, 3
    .word 100, 0, 7
    .word 255, 5, 0
    .word 256, 0, 0
    .word 511, 2, 2
    .word 512, 0, 1
    .word 1000, 7, 0
    .word 1024, 0, 0
#endif
msg_usbtest_fail: .asciz "usbtest: FAIL\r\n"
msg_usbtest_skip: .asciz "usbtest: needs USB_EP0_TEST build\r\n"
msg_poweroff:
    .asciz "poweroff: PSCI SYSTEM_OFF\r\n"
msg_poweroff_fail:
    .asciz "poweroff: PSCI refused\r\n"
msg_poweroff_fb:
    .asciz "poweroff: PMIC RTC BBPU fallback\r\n"
msg_poweroff_fb_ret:
    .asciz "poweroff: fallback returned (no reset)\r\n"
msg_clock:        .asciz "clock "
msg_clock_set:    .asciz "clock set OK "
msg_clock_tz:     .asciz "clock tz OK "
msg_clock_alarm:  .asciz "clock alarm OK "
msg_clock_alarm_off:
    .asciz "clock alarm OFF\r\n"
msg_clock_alarm_fire:
    .asciz "ALARM "
msg_clock_usage:
    .asciz "usage: clock [set HH:MM:SS|tz <+/-minutes>|alarm HH:MM|off]\r\n"
msg_pwrkey_injected: .asciz "pwrkey: injected\r\n"
msg_pwrkey_released: .asciz "pwrkey: released\r\n"
msg_pwrkey_s1:    .asciz "pwrkey: down="
msg_pwrkey_s2:    .asciz " blank="
msg_pwrkey_usage:
    .asciz "usage: pwrkey [inject|release]\r\n"
msg_pwrkey_poweroff:
    .asciz "poweroff: long-press (PWRKEY)\r\n"
#if defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
msg_memwipe_ok:   .asciz "memwipe: ok\r\n"
#endif
msg_ui:
    .asciz "ui: fb=0x"
msg_cap_unk:  .asciz "cap: unknown id\r\n"
msg_tap_hit:  .asciz "tap: hit="
msg_none:     .asciz "none\r\n"
msg_screen_ok: .asciz "screen: "
msg_screen_off: .asciz "screen: off\r\n"
msg_screen_on:  .asciz "screen: on\r\n"
msg_note_ok:   .asciz "note OK "
msg_note_bad:  .asciz "usage: note <0-3> <text>\r\n"
msg_drawer_ok: .asciz "drawer: "
msg_focus_ok:  .asciz "focus: updated\r\n"
msg_kpd_evt:   .asciz "kpd: evt="
msg_tp_xy:     .asciz "touch: xy="
msg_harness_ok:.asciz "harness: diagnostics\r\n"
msg_tp_none:   .asciz "touch: none\r\n"
msg_i2c_usage: .asciz "usage: i2c scan [<bus 0-4>]\r\n"
msg_bat_raw_ok:  .asciz "battery: raw="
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
msg_mmc_flush_err: .asciz "mmc: flush err=0x"
msg_mmc_flush_ok: .asciz "mmc: flush ok"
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
