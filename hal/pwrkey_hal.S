// hal/pwrkey_hal.S — MT6331 power-key detect via PWRAP (#46/#47).
//
// The physical power button is on the PMIC, not the KP matrix
// (kernel: KPD_PWRKEY_USE_PMIC, handler kpd_pwrkey_pmic_handler).
// Poll-based to match the shell's polled design:
//   - press edge: INT_STATUS0 (0x017E) bit0, latched; clear by
//     writing the bit back (kernel pmic.c int handlers do this).
//   - held state: TOPSTATUS (0x011E) PWRKEY_DEB bit1 (debounced
//     pin level, pressed=1) — used for long-press timing.
//   - enable: INT_CON0 (0x016C) bit0 (RG_INT_EN_PWRKEY).
// Service policy: edge toggles backlight blank (hal/pwm_hal.S);
// held >= 2000 ms sets g_pwrkey_poweroff_req, consumed by
// shell_execute (prints and runs the poweroff path). The PMIC's
// own 11 s hardware reset (TOP_RST_MISC TD code 1) remains the
// unreachable backstop.
//
// PWRKEY_HAL_TEST swaps the two PMIC reads for fake state variables
// (injected via the shell `pwrkey` command) so tests/unit/
// test_pwrkey.sh can drive press/long-press on QEMU.

.section .bss
.balign 8
g_pwrkey_fake_status: .skip 8        // test build: latched edge bit
g_pwrkey_fake_deb:    .skip 8        // test build: debounced level
g_pwrkey_press_ms:    .skip 8        // uptime ms of current press edge
g_pwrkey_active:      .skip 8        // 1 while a press is being timed
.global g_pwrkey_poweroff_req
g_pwrkey_poweroff_req: .skip 8       // shell_execute consumes + clears

.text

.equ PWRKEY_LONG_MS, 2000
.equ PWRKEY_HARD_MS, 3000

// pwrkey_rd16(x0 = pmic adr) -> x0 = data or -1. Internal wrapper:
// test fakes for 0x017E (status) and 0x011E (deb bit), else the real
// PWRAP read from hal/i2c_hal.S.
.type pwrkey_rd16, @function
pwrkey_rd16:
#ifdef PWRKEY_HAL_TEST
    cmp x0, #0x17E
    b.ne 1f
    adrp x0, g_pwrkey_fake_status
    add x0, x0, :lo12:g_pwrkey_fake_status
    ldr x0, [x0]
    ret
1:
    cmp x0, #0x11E
    b.ne 2f
    adrp x0, g_pwrkey_fake_deb
    add x0, x0, :lo12:g_pwrkey_fake_deb
    ldr x0, [x0]
    lsl x0, x0, #1                   // deb lives at bit1
    ret
2:
    mov x0, #-1                      // unsupported address in test build
    ret
#elif defined(PLATFORM_MT6795)
    b pwrap_read16
#else
    mov x0, #-1                      // no PMIC on this platform
    ret
#endif

// pwrkey_wr16(x0 = adr, x1 = data). Test build: writing the status
// register clears the fake edge bit; other writes pass through.
.type pwrkey_wr16, @function
pwrkey_wr16:
#ifdef PWRKEY_HAL_TEST
    cmp x0, #0x17E
    b.ne 1f
    adrp x0, g_pwrkey_fake_status
    add x0, x0, :lo12:g_pwrkey_fake_status
    str xzr, [x0]
    mov x0, #0
    ret
1:
    mov x0, #-1
    ret
#elif defined(PLATFORM_MT6795)
    b pwrap_write16
#else
    mov x0, #-1
    ret
#endif

// pmic_pwrkey_init() — enable the PWRKEY interrupt source so the
// status latch works; best-effort (read failure is tolerated).
// TEMP diagnostics (#46 on-device debug): PKRD=/PKWR= expdb records
// show whether the INT_CON0 read-modify-write reaches the PMIC.
.global pmic_pwrkey_init
.type pmic_pwrkey_init, @function
pmic_pwrkey_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, xzr, [sp, #-16]!
#if defined(PLATFORM_MT6795) && !defined(PWRKEY_HAL_TEST)
    mov x0, #0x016C                  // INT_CON0
    bl pwrap_read16
    mov x19, x0
    adr x0, msg_pk_rd
    mov x1, x19
    bl tp_log_hex
    cmn x19, #1
    b.eq pwrkey_init_done            // read failed: leave as-is
    orr x1, x19, #1                  // RG_INT_EN_PWRKEY bit0
    mov x0, #0x016C
    bl pwrap_write16
    mov x19, x0
    adr x0, msg_pk_wr
    mov x1, x19
    bl tp_log_hex
#endif
pwrkey_init_done:
    ldp x19, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// pmic_pwrkey_event() -> x0 = 1 if a fresh press edge was latched
// (consumes/clears it), else 0.
.global pmic_pwrkey_event
.type pmic_pwrkey_event, @function
pmic_pwrkey_event:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #0x017E                  // INT_STATUS0
    bl pwrkey_rd16
    cmn x0, #1
    b.eq pwrkey_event_none           // -1: bus timeout, not an edge
    tst x0, #1
    b.eq pwrkey_event_none
    mov x0, #0x017E
    mov x1, #1
    bl pwrkey_wr16                   // clear by write-back
    mov x0, #1
    b pwrkey_event_done
pwrkey_event_none:
    mov x0, #0
pwrkey_event_done:
    ldp x29, x30, [sp], #16
    ret

// pmic_pwrkey_down() -> x0 = 1 while the button is held (debounced).
.global pmic_pwrkey_down
.type pmic_pwrkey_down, @function
pmic_pwrkey_down:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #0x011E                  // TOPSTATUS
    bl pwrkey_rd16
    cmn x0, #1
    b.eq pwrkey_down_none
    ubfx x0, x0, #1, #1              // PWRKEY_DEB bit1
    b pwrkey_down_done
pwrkey_down_none:
    mov x0, #0
pwrkey_down_done:
    ldp x29, x30, [sp], #16
    ret

// pmic_pwrkey_inject() — test build: latch a press edge + held deb.
// Real build: no-op (kept so the shell command links everywhere).
.global pmic_pwrkey_inject
.type pmic_pwrkey_inject, @function
pmic_pwrkey_inject:
#ifdef PWRKEY_HAL_TEST
    adrp x9, g_pwrkey_fake_status
    add x9, x9, :lo12:g_pwrkey_fake_status
    mov x10, #1
    str x10, [x9]
    adrp x9, g_pwrkey_fake_deb
    add x9, x9, :lo12:g_pwrkey_fake_deb
    str x10, [x9]
#endif
    ret

// pmic_pwrkey_release() — test build: debounced level back to idle.
.global pmic_pwrkey_release
.type pmic_pwrkey_release, @function
pmic_pwrkey_release:
#ifdef PWRKEY_HAL_TEST
    adrp x9, g_pwrkey_fake_deb
    add x9, x9, :lo12:g_pwrkey_fake_deb
    str xzr, [x9]
#endif
    ret

// pmic_pwrkey_poll_service() — called from the shell idle loop.
// Edge: toggle backlight blank, stamp press time.
// Short press (< 2000 ms): toggle screen blank/unblank.
// Held >= 2000 ms: ask the shell to run its normal poweroff path.
// If that returns, force the PMIC fallback after 3000 ms held.
// Release clears the timer.
// Returns x0 = 1 when an edge toggle happened.
.global pmic_pwrkey_poll_service
.type pmic_pwrkey_poll_service, @function
pmic_pwrkey_poll_service:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    bl pmic_pwrkey_event             // x0 = edge?
    mov x19, x0
    bl pmic_pwrkey_down              // x0 = held?
    mov x20, x0
    cbnz x19, pkey_edge
    // No fresh edge: maintain hold timing.
    adrp x9, g_pwrkey_active
    add x9, x9, :lo12:g_pwrkey_active
    ldr x9, [x9]
    cbz x9, pkey_none
    cbz x20, pkey_released
    bl timer_uptime_ms
    adrp x9, g_pwrkey_press_ms
    add x9, x9, :lo12:g_pwrkey_press_ms
    ldr x9, [x9]
    sub x0, x0, x9
    cmp x0, #PWRKEY_LONG_MS
    b.lo pkey_none
    // Long press: ask the shell to run the normal shutdown path. Keep
    // tracking this hold so a returned/failed soft shutdown can be forced.
    adrp x9, g_pwrkey_poweroff_req
    add x9, x9, :lo12:g_pwrkey_poweroff_req
    mov x10, #1
    str x10, [x9]
    cmp x0, #PWRKEY_HARD_MS
    b.hs pkey_hard_check
    b pkey_none
pkey_hard_check:
    // The orderly path did not power the board off. Fall back to the
    // platform's PMIC poweroff sequence while the key remains held.
    adrp x9, g_pwrkey_active
    add x9, x9, :lo12:g_pwrkey_active
    str xzr, [x9]
    bl platform_poweroff_fallback
    b pkey_none
pkey_released:
    adrp x9, g_pwrkey_active
    add x9, x9, :lo12:g_pwrkey_active
    str xzr, [x9]
    b pkey_none
pkey_edge:
    adr x0, msg_pk_edge                // TEMP diagnostic: edge latched
    mov x1, #1
    bl tp_log_hex
    bl timer_uptime_ms
    adrp x9, g_pwrkey_press_ms
    add x9, x9, :lo12:g_pwrkey_press_ms
    str x0, [x9]
    adrp x9, g_pwrkey_active
    add x9, x9, :lo12:g_pwrkey_active
    mov x10, #1
    str x10, [x9]
    bl pwm_is_blank
    cbnz x0, pkey_unblank
    bl pwm_blank
    b pkey_toggled
pkey_unblank:
    bl pwm_unblank
pkey_toggled:
    mov x0, #1
    b pkey_done
pkey_none:
    mov x0, #0
pkey_done:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_pk_rd:   .asciz "PKRD="
msg_pk_wr:   .asciz "PKWR="
msg_pk_edge: .asciz "PKEDGE="
