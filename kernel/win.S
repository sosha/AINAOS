// kernel/win.S — windowed EL0 app manager + compositor (#56).
//
// One windowed EL0 app at a time (demo scope). The app draws into an
// offscreen kernel surface mapped into its user space
// (user_map_fb_surface); SYS_FB_FLUSH composites the surface into the
// frontbuffer at the window rect (win_flush_current). Touch taps are
// routed by rect (win_touch_route): inside -> queued for the app
// (SYS_TOUCH_READ), outside -> close. Launch is via the APP.DEMO
// capability (HOME "AppDemo" tile); close via outside tap, keypad
// LONG (shell idle), or app self-exit (win_poll reaps + re-renders).
//
// The demo app (user/appdemo.S, embedded via user/appdemo_blob.S) is
// exec'd windowed: flat_exec creates the task, and until it exits or
// is killed it owns the window (g_win_pid). Coordinates delivered to
// the app are window-local.

.equ WIN_X,      120
.equ WIN_Y,      520
.equ WIN_W,      1200
.equ WIN_H,      1440
.equ WIN_STRIDE, WIN_W * 4
.equ WIN_SURF_SIZE, WIN_W * WIN_H * 4

.equ EVT_DOWN,   1
.equ EVT_UP,     2
.equ EVT_SIZE,   16
.equ EVT_COUNT,  16                  // power of two (ring mask)

.equ TCB_STATE_OFF, 140              // mirrors sched.S / syscall.S
.equ TCB_SIZE_CUR,  688
.equ ST_UNUSED,  0
.equ ST_EXITED,  4

.equ WIN_ESRCH,  -3
.equ WIN_ENODEV, -19

.section .bss
.balign 4
.global g_win_pid
g_win_pid:     .zero 4               // window-owning task id, 0 = none
g_win_x:       .zero 4
g_win_y:       .zero 4
g_win_w:       .zero 4
g_win_h:       .zero 4
g_win_down_in: .zero 4               // 1 while a routed down awaits its up
g_win_down_lx: .zero 4               // window-local coords of that down
g_win_down_ly: .zero 4
g_win_evt_head:  .zero 4
g_win_evt_tail:  .zero 4
g_win_evt_count: .zero 4
g_win_evt_seq:   .zero 4
g_win_evt_q:
    .zero EVT_COUNT * EVT_SIZE       // {type, x, y, seq} x16
.balign 16
// Offscreen window surface: NOBITS section outside .bss so the early
// boot zero loop does not have to touch 6.9 MB before UART/MMU init.
// Cleared in win_launch (with caches/MMU live) before the app runs.
.section .winsurf,"aw",@nobits
.balign 16
.global g_win_surface
g_win_surface:
    .zero WIN_SURF_SIZE              // offscreen window surface (packed)

.section .text
.align 4

// ------------------------------------------------------------
// win_evt_reset() — drop all queued events. Clobbers x9-x11.
win_evt_reset:
    adrp x9, g_win_evt_head
    add x9, x9, :lo12:g_win_evt_head
    str wzr, [x9]
    adrp x9, g_win_evt_tail
    add x9, x9, :lo12:g_win_evt_tail
    str wzr, [x9]
    adrp x9, g_win_evt_count
    add x9, x9, :lo12:g_win_evt_count
    str wzr, [x9]
    ret

// win_evt_push(w0 = type, w1 = x, w2 = y) — drop if full.
// Clobbers x9-x12; preserves x19+.
win_evt_push:
    adrp x9, g_win_evt_count
    add x9, x9, :lo12:g_win_evt_count
    ldr w10, [x9]
    cmp w10, #EVT_COUNT
    b.hs 9f
    str w10, [sp, #-16]!             // stash count (survives head reloads below)
    adrp x11, g_win_evt_head
    add x11, x11, :lo12:g_win_evt_head
    ldr w11, [x11]                   // head slot
    adrp x12, g_win_evt_q
    add x12, x12, :lo12:g_win_evt_q
    lsl x11, x11, #4
    add x12, x12, x11                // slot ptr
    str w0, [x12, #0]
    str w1, [x12, #4]
    str w2, [x12, #8]
    adrp x11, g_win_evt_seq
    add x11, x11, :lo12:g_win_evt_seq
    ldr w13, [x11]                   // seq temp in w13: x12 holds the slot ptr
    str w13, [x12, #12]
    add w13, w13, #1
    str w13, [x11]
    adrp x11, g_win_evt_head
    add x11, x11, :lo12:g_win_evt_head
    ldr w12, [x11]
    add w12, w12, #1
    and w12, w12, #(EVT_COUNT - 1)
    str w12, [x11]
    ldr w10, [sp], #16               // restore count
    add w10, w10, #1
    adrp x9, g_win_evt_count
    add x9, x9, :lo12:g_win_evt_count
    str w10, [x9]
9:
    ret

// win_is_owner(x0 = task) -> x0 = 1 if task owns the window.
win_is_owner:
    adrp x9, g_win_pid
    add x9, x9, :lo12:g_win_pid
    ldr w9, [x9]
    cmp w0, w9
    b.ne 1f
    mov x0, #1
    ret
1:
    mov x0, #0
    ret

// ------------------------------------------------------------
// win_launch() -> x0 = pid (>0) or -errno. Execs the embedded demo
// app windowed. Relaunch closes any running windowed app first.
// Results are expdb-logged (WINPID=/WINERR=, component "touch" via
// tp_log_hex) so a failed EL0 exec is diagnosable from TWRP.
// ------------------------------------------------------------
.global win_launch
.type win_launch, @function
win_launch:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    adrp x9, g_win_pid
    add x9, x9, :lo12:g_win_pid
    ldr w9, [x9]
    cbz x9, 1f
    bl win_close                     // relaunch: close the old app first
1:
    // Clear the offscreen surface (kept out of .bss; see boot zero loop).
    adrp x9, g_win_surface
    add x9, x9, :lo12:g_win_surface
    mov x10, #WIN_H
    mov x11, #(WIN_W * 4 / 16)
2:
    stp xzr, xzr, [x9], #16
    subs x11, x11, #1
    b.ne 2b
    mov x11, #(WIN_W * 4 / 16)
    subs x10, x10, #1
    b.ne 2b

    adr x0, appdemo_blob_start
    adr x9, appdemo_blob_end
    sub x1, x9, x0                   // len
    mov x2, #0                       // auto-allocated kernel stack
    adr x3, win_argv0
    bl flat_exec
    mov x20, x0
    cmp x20, #0
    b.gt 2f
    adr x0, msg_win_err
    mov x1, x20
    bl tp_log_hex
    adr x0, msg_win_launch_fail
    bl uart_puts
    mov x0, x20
    b 9f
2:
    adrp x9, g_win_pid
    add x9, x9, :lo12:g_win_pid
    str w20, [x9]
    mov w10, #WIN_X
    adrp x9, g_win_x
    add x9, x9, :lo12:g_win_x
    str w10, [x9]
    mov w10, #WIN_Y
    adrp x9, g_win_y
    add x9, x9, :lo12:g_win_y
    str w10, [x9]
    mov w10, #WIN_W
    adrp x9, g_win_w
    add x9, x9, :lo12:g_win_w
    str w10, [x9]
    mov w10, #WIN_H
    adrp x9, g_win_h
    add x9, x9, :lo12:g_win_h
    str w10, [x9]
    bl win_evt_reset
    adrp x9, g_win_down_in
    add x9, x9, :lo12:g_win_down_in
    str wzr, [x9]
    adr x0, msg_win_p1
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_win_crlf
    bl uart_puts
    adr x0, msg_win_pid_log
    mov x1, x20
    bl tp_log_hex
    bl task_yield                      // give the new EL0 app its first slice
    mov x0, x20
9:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// win_close() -> x0 = 0. Kills the windowed app (if any), clears
// window state, renders HOME. Safe to call with no app running.
// ------------------------------------------------------------
.global win_close
.type win_close, @function
win_close:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
    adrp x9, g_win_pid
    add x9, x9, :lo12:g_win_pid
    ldr w19, [x9]
    cbz w19, 9f
    str wzr, [x9]
    mov x0, x19
    bl task_kill
    bl win_evt_reset
    adrp x9, g_win_down_in
    add x9, x9, :lo12:g_win_down_in
    str wzr, [x9]
    adr x0, msg_win_close
    bl uart_puts
    bl fb_ui_render
9:
    mov x0, #0
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// win_poll() -> x0 = 0. Shell-idle reaper: if the windowed app has
// exited on its own, clear the window and render HOME.
// ------------------------------------------------------------
.global win_poll
.type win_poll, @function
win_poll:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    adrp x9, g_win_pid
    add x9, x9, :lo12:g_win_pid
    ldr w19, [x9]
    cbz w19, 9f
    adrp x9, g_tcb_array
    add x9, x9, :lo12:g_tcb_array
    mov x10, #TCB_SIZE_CUR
    mul x10, x19, x10
    add x9, x9, x10
    ldr w10, [x9, #TCB_STATE_OFF]
    cbz w10, 2f                      // UNUSED (reaped): cleanup below
    cmp w10, #ST_EXITED
    b.ne 9f                          // still alive
2:
    adrp x9, g_win_pid
    add x9, x9, :lo12:g_win_pid
    str wzr, [x9]
    bl win_evt_reset
    adrp x9, g_win_down_in
    add x9, x9, :lo12:g_win_down_in
    str wzr, [x9]
    adr x0, msg_win_exited
    bl uart_puts
    bl fb_ui_render
9:
    mov x0, #0
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// win_touch_route(x0 = x, x1 = y) -> x0 = 1 consumed / 0 pass to ui_tap.
// Absolute panel coords. Inside the window: queue a DOWN event with
// window-local coords. Outside: close the app. No app: not consumed.
// ------------------------------------------------------------
.global win_touch_route
.type win_touch_route, @function
win_touch_route:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    adrp x9, g_win_pid
    add x9, x9, :lo12:g_win_pid
    ldr w9, [x9]
    cbz x9, 8f                       // no window: pass through
    sub x21, x19, #WIN_X
    cmp x21, #WIN_W
    b.hs 7f
    sub x22, x20, #WIN_Y
    cmp x22, #WIN_H
    b.hs 7f
    // inside: remember locals for the matching UP, queue DOWN.
    adrp x9, g_win_down_in
    add x9, x9, :lo12:g_win_down_in
    mov w10, #1
    str w10, [x9]
    adrp x9, g_win_down_lx
    add x9, x9, :lo12:g_win_down_lx
    str w21, [x9]
    adrp x9, g_win_down_ly
    add x9, x9, :lo12:g_win_down_ly
    str w22, [x9]
    mov w0, #EVT_DOWN
    mov w1, w21
    mov w2, w22
    bl win_evt_push
    mov x0, #1
    b 9f
7:                                   // outside the window: close the app
    bl win_close
    mov x0, #1
    b 9f
8:
    mov x0, #0
9:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// win_touch_up() -> x0 = 0. Queue an UP event if the preceding down
// was routed inside the window. Called from the shell on finger-up.
// ------------------------------------------------------------
.global win_touch_up
.type win_touch_up, @function
win_touch_up:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    adrp x9, g_win_pid
    add x9, x9, :lo12:g_win_pid
    ldr w9, [x9]
    cbz x9, 9f
    adrp x9, g_win_down_in
    add x9, x9, :lo12:g_win_down_in
    ldr w19, [x9]
    cbz w19, 9f
    str wzr, [x9]
    adrp x9, g_win_down_lx
    add x9, x9, :lo12:g_win_down_lx
    ldr w19, [x9]
    adrp x9, g_win_down_ly
    add x9, x9, :lo12:g_win_down_ly
    ldr w20, [x9]
    mov w0, #EVT_UP
    mov w1, w19
    mov w2, w20
    bl win_evt_push
9:
    mov x0, #0
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// win_touch_read(x0 = out{type,x,y,seq}, x1 = nonblock)
//   -> x0 = 0 / -ESRCH (not the owner) / -EFAULT / -EAGAIN.
// Blocks (yielding) when nonblock == 0 and the queue is empty.
// Called from SYS_TOUCH_READ dispatch (syscall.S): x19-x24 of the
// dispatch frame are already saved by the caller.
// ------------------------------------------------------------
.global win_touch_read
.type win_touch_read, @function
win_touch_read:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                      // out
    mov x20, x1                      // nonblock

    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    ldr x0, [x9]
    bl win_is_owner
    cbz x0, 8f

    mov x0, x19
    mov x1, #16
    bl user_range_ok
    cbnz x0, 9f                      // -EFAULT passthrough

1:
    adrp x9, g_win_evt_count
    add x9, x9, :lo12:g_win_evt_count
    ldr w10, [x9]
    cbz w10, 2f
    adrp x11, g_win_evt_tail
    add x11, x11, :lo12:g_win_evt_tail
    ldr w11, [x11]
    adrp x12, g_win_evt_q
    add x12, x12, :lo12:g_win_evt_q
    lsl x11, x11, #4
    add x12, x12, x11                // src slot
    ldr w9, [x12, #0]
    str w9, [x19, #0]
    ldr w9, [x12, #4]
    str w9, [x19, #4]
    ldr w9, [x12, #8]
    str w9, [x19, #8]
    ldr w9, [x12, #12]
    str w9, [x19, #12]
    adrp x11, g_win_evt_tail
    add x11, x11, :lo12:g_win_evt_tail
    ldr w12, [x11]
    add w12, w12, #1
    and w12, w12, #(EVT_COUNT - 1)
    str w12, [x11]
    adrp x9, g_win_evt_count
    add x9, x9, :lo12:g_win_evt_count
    ldr w10, [x9]
    sub w10, w10, #1
    str w10, [x9]
    mov x0, #0
    b 9f
2:
    cbnz x20, 7f
    bl task_yield
    b 1b
7:
    mov x0, #-11                     // -EAGAIN
    b 9f
8:
    mov x0, #WIN_ESRCH
9:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// win_fb_info(x0 = out24, x1 = current_task)
//   -> x0 = 0 handled-ok / 1 not-owner / WIN_ENODEV handled-fail.
// Caller (sys_fb_info) has range-checked out. Maps the window
// surface into the owner task and fills window geometry.
// ------------------------------------------------------------
.global win_fb_info
.type win_fb_info, @function
win_fb_info:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov x19, x0                      // out
    mov x20, x1                      // task
    mov x0, x1
    bl win_is_owner
    cbz x0, 8f                       // not the window owner: legacy path

    adrp x1, g_win_surface
    add x1, x1, :lo12:g_win_surface
    mov x2, #WIN_W
    mov x9, #WIN_H
    mul x2, x2, x9
    lsl x2, x2, #2                   // size = W*H*4
    mov x0, x20
    bl user_map_fb_surface
    mov x21, x0
    cbz x21, 7f
    str x21, [x19, #0]
    mov w9, #WIN_W
    str w9, [x19, #8]
    mov w9, #WIN_H
    str w9, [x19, #12]
    mov w9, #WIN_STRIDE
    str w9, [x19, #16]
    mov w9, #1                       // fmt RGBA8888
    str w9, [x19, #20]
    mov x0, #0
    b 9f
7:
    mov x0, #WIN_ENODEV
    b 9f
8:
    mov x0, #1
9:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// win_flush_current() -> x0 = 1 if the caller owns the window (the
// surface was composited into the frontbuffer; the caller still
// runs fb_flush for the cache-clean + scanout trigger), else 0.
// ------------------------------------------------------------
.global win_flush_current
.type win_flush_current, @function
win_flush_current:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    ldr x0, [x9]
    bl win_is_owner
    cbz x0, 8f

    adrp x22, g_fb_base
    add x22, x22, :lo12:g_fb_base
    ldr x22, [x22]
    cbz x22, 8f                      // no FB: not handled
    adrp x23, g_fb_stride
    add x23, x23, :lo12:g_fb_stride
    ldr w23, [x23]                   // 4-byte global (g_fb_ovl_en follows!)
    cbz x23, 8f

    // Clean the surface cache lines to PoC before reading it at EL1.
    adrp x19, g_win_surface
    add x19, x19, :lo12:g_win_surface
    mov x20, x19
    mov x9, #WIN_W
    mov x10, #WIN_H
    mul x9, x9, x10
    lsl x9, x9, #2
    add x20, x20, x9                 // surface end
    bic x19, x19, #63
1:
    cmp x19, x20
    b.hs 2f
    dc cvac, x19
    add x19, x19, #64
    b 1b
2:
    // dst row 0 = fb + WIN_Y*fb_stride + WIN_X*4
    mov x24, #WIN_Y
    mul x24, x24, x23
    add x22, x22, x24
    mov x9, #WIN_X
    lsl x9, x9, #2
    add x22, x22, x9
    // per-row advance after the copy: fb_stride - WIN_W*4 (into x24)
    mov x24, x23
    mov x9, #WIN_W
    lsl x9, x9, #2
    sub x24, x24, x9
    adrp x21, g_win_surface
    add x21, x21, :lo12:g_win_surface
    mov w19, #WIN_H                  // rows left (x19 free now)
3:
    mov x9, #(WIN_W * 4 / 16)        // 16-byte chunks per row
4:
    ldp x10, x11, [x21], #16
    stp x10, x11, [x22], #16
    subs x9, x9, #1
    b.ne 4b
    add x22, x22, x24                // dst += stride - copied
    subs w19, w19, #1
    b.ne 3b
    dsb sy
    mov x0, #1
    b 9f
8:
    mov x0, #0
9:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
win_argv0:       .asciz "appdemo"
msg_win_p1:      .asciz "win: launch pid="
msg_win_crlf:    .asciz "\r\n"
msg_win_close:   .asciz "win: close\r\n"
msg_win_exited:  .asciz "win: exited\r\n"
msg_win_launch_fail: .asciz "win: launch failed\r\n"
msg_win_pid_log: .asciz "WINPID="
msg_win_err:     .asciz "WINERR="
