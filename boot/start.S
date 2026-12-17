// boot/start.S — AINAOS stage-1 entry point (AArch64, bare metal)
// Linked at 0x40080000 by boot/linker.ld.

.section .text.boot
.align 4
.global _start
.type _start, @function
_start:
// SMP reset park (#146): on machines where firmware starts every core
// (QEMU virt,secure=on; some real firmware), secondaries must not race
// the boot CPU through MMIO/GIC setup below. Park aff0 != 0 cores here
// until smp_init sets their g_smp_release flag (in .data, so the BSS
// zero loop on the boot CPU cannot race the poll), then enter the same
// secondary bring-up tail as a PSCI CPU_ON release. Cores held off by
// firmware (plain virt, MT6795 LK) never reach this code. x9/x10 only;
// incoming x0 (DTB pointer) is preserved for the boot CPU path.
mrs x9, mpidr_el1
and x9, x9, #0xff
cbz x9, smp_primary_entry
mov x10, x9                        // x10 = aff0 across the park loop
smp_park_loop:
adrp x9, g_smp_release
add x9, x9, :lo12:g_smp_release
ldr x9, [x9, x10, lsl #3]
cbnz x9, secondary_reset_entry
wfi
b smp_park_loop
smp_primary_entry:
// Save incoming x0 (DTB physical pointer from LK / QEMU per ARM64 boot ABI)
// in x20 until .bss is zeroed; x20 is untouched across the EL3 drop and BSS loop.
mov x20, x0

// If we were entered at EL3 (QEMU virt,secure=on, or a secure firmware that
// hands over before dropping), move to non-secure EL1 before touching the EL1
// timer/GIC interface. LK on the phone hands over at EL1 NS, so this is a
// no-op there. The stack must be set after the drop: SP_EL1 is separate from
// SP_EL3 and starts undefined.
mrs x0, CurrentEL
lsr x0, x0, #2
and x0, x0, #3
cmp x0, #3
b.ne check_el2

// PPI 30 (non-secure physical timer) must be Group 1 in a security-aware GIC.
// GICD_IGROUPR is writable only from the secure side, so program just that bit
// here; the rest of the GIC init runs later in non-secure EL1 (issue #98).
#ifdef UART_MT6795
movz x0, #0x1022, lsl #16
movk x0, #0x1000            // GICD at 0x10221000
#else
movz x0, #0x0800, lsl #16   // GICD at 0x08000000
#endif
mov w1, #1
lsl w1, w1, #30
str w1, [x0, #0x080]        // GICD_IGROUPR0: PPI 30 -> Group 1

// Allow all priorities on the (secure-owned) CPU interface. The non-secure
// view of GICC_PMR only covers the upper half and reads as 0 (all masked)
// until the secure side sets it, and non-secure writes are ignored while the
// secure value is in the lower half.
#ifdef UART_MT6795
movz x0, #0x1022, lsl #16
movk x0, #0x2000            // GICC at 0x10222000
#else
movz x0, #0x0801, lsl #16   // GICC at 0x08010000
#endif
mov w1, #0xff
str w1, [x0, #0x004]        // GICC_PMR = 0xFF

// SCR_EL3: non-secure (bit0) and AArch64 at EL2 (bit10).
movz x0, #0x0401
msr scr_el3, x0
isb

// EL2: AArch64 at EL1, IRQs routed to EL1, and no timer traps for EL1.
movz x0, #0x8000, lsl #16   // HCR_EL2.RW = 1
msr hcr_el2, x0
mov x0, #3                  // CNTHCTL_EL2.EL1PCTEN | EL1PCEN
msr cnthctl_el2, x0
isb

// Return to EL1h with all exceptions masked.
adr x0, 1f
msr elr_el3, x0
mov x0, #0x3c5              // EL1h, DAIF all set
msr spsr_el3, x0
eret

check_el2:
cmp x0, #2
b.ne 1f

// Entered at EL2 (#113): configure EL2 pass-through and drop cleanly to EL1h
// so MMU/VBAR_EL1/SPSR_EL1/ELR_EL1 match the rest of the kernel.
movz x0, #0x8000, lsl #16   // HCR_EL2.RW = 1 (AArch64 EL1)
msr hcr_el2, x0
mov x0, #3                  // CNTHCTL_EL2.EL1PCTEN | EL1PCEN
msr cnthctl_el2, x0
msr cntvoff_el2, xzr
msr cptr_el2, xzr           // allow EL1/EL0 FP/SIMD without EL2 traps
msr hstr_el2, xzr
isb
adr x0, 1f
msr elr_el2, x0
mov x0, #0x3c5              // EL1h, DAIF masked
msr spsr_el2, x0
eret

1:
// Stack: grow down from a private 4 KiB stack in .bss.
adr x1, __stack_top
mov sp, x1

// Relocate .fontdata from its packed LMA (right after .data, i.e. at
// __bss_start) to its VMA after .bss, before the zero loop below
// overwrites the source hole. No overlap: dst starts at __bss_end,
// past the end of the source range. (Boot-latency trim: the flat
// payload carries no multi-MB zero hole for LK to inflate.)
adrp x0, __bss_start
add x0, x0, :lo12:__bss_start        // src = LMA
adrp x1, __fontdata_start
add x1, x1, :lo12:__fontdata_start   // dst = VMA
adrp x2, __fontdata_end
add x2, x2, :lo12:__fontdata_end
fontdata_copy_loop:
cmp x1, x2
b.hs fontdata_copy_done
ldr x3, [x0], #8
str x3, [x1], #8
b fontdata_copy_loop
fontdata_copy_done:

// Zero .bss. The linker marks it NOLOAD, so the loader may leave it
// uninitialized (LK does on hardware). Do this before any .bss use.
adrp x1, __bss_start
add x1, x1, :lo12:__bss_start
adrp x2, __bss_end
add x2, x2, :lo12:__bss_end
bss_zero_loop:
cmp x1, x2
b.hs bss_zero_done
str xzr, [x1], #8
b bss_zero_loop
bss_zero_done:

adrp x1, g_dtb_addr
add x1, x1, :lo12:g_dtb_addr
str x20, [x1]

#ifdef UART_MT6795
// Disable MediaTek TOPRGU watchdog (0x10007000) immediately so hardware WDT
// left armed by LK does not reset the SoC while bringing up UART/MMU/fb.
movz x0, #0x1000, lsl #16
movk x0, #0x7000
movz w1, #0x2200, lsl #16   // MTK_WDT_MODE_KEY | 0 (ENABLE=0)
str w1, [x0]
dsb sy
#endif

// Set exception vector base (VBAR_EL1/EL2) to the vector table at 0x40080000+0x800.
mrs x0, CurrentEL
lsr x0, x0, #2
and x0, x0, #3
cmp x0, #2
b.eq 1f
adrp x1, __vectors_start2
add x1, x1, :lo12:__vectors_start2
msr vbar_el1, x1
b 2f

1:
adrp x1, __vectors_start2
add x1, x1, :lo12:__vectors_start2
msr vbar_el2, x1

2:

// Mask all exceptions while we bring up the basics.
msr daifset, #0xf

// ---- Very early diagnostic: VBAR + exceptions up — red stripe at Y=5 ----
#ifdef PLATFORM_MT6795
    mov x0, #5
    movz w1, #0x00FF
    movk w1, #0xFF00, lsl #16       // 0xFF0000FF red
    bl fb_stripe_early
#endif

// Enable FP/SIMD (NEON) at EL1 and EL0 (CPACR_EL1.FPEN = 0b11, bits [21:20]).
mrs x0, cpacr_el1
orr x0, x0, #(3 << 20)
msr cpacr_el1, x0
isb

// Initialize UART: QEMU PL011 at 0x09000000, MT6795 UART0 at 0x11002000.
#ifdef UART_QEMU
movz x0, #0x0900, lsl #16
#else
movz x0, #0x1100, lsl #16   // 0x11000000
movk x0, #0x2000// 0x11002000
#endif
bl uart_set_base
mov x2, x0                  // save base: uart_calc_divisor clobbers x0
bl uart_calc_divisor        // x0 = CNTFRQ / (16 * 921600), not a hardcoded guess
mov x1, x0                  // x1 = divisor
mov x0, x2                  // restore base for uart_init (issue #91)
bl uart_init

// ---- Diagnostic: after uart_init — green stripe at Y=15 ----
#ifdef PLATFORM_MT6795
    mov x0, #15
    movz w1, #0xFF00
    movk w1, #0x00FF, lsl #16       // 0xFF00FF00 green
    bl fb_stripe_early
#endif

// Announce ourselves immediately so we see output even if later init hangs.
adr x0, msg_boot
bl uart_puts

// Banner.
adr x0, msg_v01
bl uart_puts

#ifdef UART_RX_HOLD
    // Test-only window for the boot-time type-ahead test (#100). Hold the
    // machine here for ~300 ms after RX has been enabled but before the shell
    // exists, so the host can deliver input deterministically. If uart_init()
    // did not enable RXE, the bytes delivered here are dropped by the PL011
    // and the test fails; timer_init() has not run yet, so read CNTFRQ directly.
    mrs x9, cntfrq_el0
    lsr x9, x9, #2                   // quarter of a second
    mrs x10, cntpct_el0
    add x10, x10, x9
1:
    mrs x11, cntpct_el0
    cmp x11, x10
    b.lo 1b
#endif

// Initialize MMU + caches (identity map 0x0-0x7FFFFFFFFF = 512 GB, 39-bit VA).
// UART, GIC and timer MMIO must keep working after this point: the identity
// map marks the first 1 GB Device-nGnRnE (issue #20).
bl mmu_init
bl mmu_dump

#ifdef PLATFORM_MT6795
    // ---- Safe earliest diagnostic: MMU + VBAR are up — green stripe at Y=10 ----
    movz x24, #0x1400, lsl #16       // OVL0_BASE = 0x1400C000
    movk x24, #0xC000
    ldr w21, [x24, #0xF40]           // OVL0_L0_ADDR = fb base
    cbz x21, 999f                    // no fb, skip
    ldr w22, [x24, #0x44]            // OVL0_L0_PITCH = stride
    cbz w22, 999f
    mov x25, #1440                   // width (pixels)
    mov x26, #32                     // rows
    mov x27, #10                     // y start
    movz w20, #0xFF00
    movk w20, #0xFF00, lsl #16       // 0xFF00FF00 green
    mov x0, x27
    mul x0, x0, x22                  // y * stride
    add x0, x21, x0                  // + fb base
    mov x28, #0                      // x = 0
1:
    cmp x28, x25
    b.hs 2f
    str w20, [x0, x28, lsl #2]
    add x28, x28, #1
    b 1b
2:
    add x27, x27, #1
    subs x26, x26, #1
    b.gt 1b
999:
#endif

#ifdef BUDDY_SELFTEST
    // Buddy allocator self-test (#168): initialize heap and test alloc/free.
    bl buddy_init
    bl buddy_selftest
#endif

#ifdef FAULT_SELFTEST
bl fault_selftest
#endif

// Initialize GIC: QEMU virt GIC-400 at 0x08000000/0x08010000, MT6795 GIC-400 at 0x10221000/0x10222000.
// 32-bit addresses need movz+movk: a plain `mov` cannot encode them in one instruction.
#ifdef UART_MT6795
movz x0, #0x1022, lsl #16   // 0x10220000
movk x0, #0x1000            // 0x10221000 (GICD)
movz x1, #0x1022, lsl #16   // 0x10220000
movk x1, #0x2000            // 0x10222000 (GICC)
#else
movz x0, #0x0800, lsl #16   // 0x08000000 (GICD)
movz x1, #0x0801, lsl #16   // 0x08010000 (GICC)
#endif
bl gic_set_base
bl gic_init

// Board IRQ table (Phase 2): publish g_board_uart_intid + g_board_timer_ppi
// before timer_init routes the timer PPI through g_board_timer_ppi.
// The returned UART INTID is consumed again on the shell path below.
bl board_irq_init

// Record MPIDR_EL1 for CPU affinity. QEMU virt / cortex-a53: aff0 (bottom 8
// bits) is the logical CPU number, so aff0 = 0 on the boot CPU.
mrs x0, mpidr_el1
adr x1, g_mpidr
str x0, [x1]

// Initialize generic timer.
bl timer_init

// Timer self-test (acceptance build only: it waits one second).
#ifdef CORE_SELFTEST
    bl timer_selftest
#endif

// MMC fault-injection self-test (#103, make mmcselfelf): exercises the
// real MSDC driver's retry/classification logic against fake MMIO.
// Runs after timer_init so udelay() works; falls through to normal boot.
#ifdef MMC_SELFTEST
    bl mmc_fault_selftest
#endif

// AINA-FS write-path self-test (#34, make afsselfelf): points the QEMU
// MMC stub at the RAM FS image loaded by the harness at 0x46000000 and
// runs afs_write_selftest (mount/create/write/read/unlink incl. ind2).
#ifdef AFS_SELFTEST
    adrp x0, g_mmc_stub_base
    add x0, x0, :lo12:g_mmc_stub_base
    movz x1, #0x4600, lsl #16        // 0x46000000
    str x1, [x0]
    bl afs_write_selftest
#endif

#ifdef FSRAM_SELFTEST
    // initfs acceptance (#53, make initfself): point the QEMU MMC stub at
    // the harness-loaded RAM FS image (0x46000000, host-populated with
    // /init.conf via tools/ainafs.py) and mount it directly — the stub
    // disk has no GPT, so SYS_AINA_MOUNT later reports already-mounted
    // and SYS_AINA_OPEN exercises the real resolver/fd path from EL0.
    adrp x0, g_mmc_stub_base
    add x0, x0, :lo12:g_mmc_stub_base
    movz x1, #0x4600, lsl #16        // 0x46000000
    str x1, [x0]
    mov x0, #0
    movz x1, #16384                  // 2048 FS blocks, in sectors
    bl afs_mount
    // Result ignored: init logs the outcome via SYS_AINA_MOUNT/open.
#endif

#ifdef EXPDB_BOOT_SELFTEST
    // expdb boot-log acceptance (#108, make expdbelf): point the QEMU
    // MMC stub at the harness-loaded GPT disk (0x46000000) so the boot
    // expdb_init below finds the expdb partition and logs the boot
    // stages. Deliberately NO afs_mount here (unlike FSRAM_SELFTEST):
    // ainafs.S is not linked in this image, so init's SYS_AINA_MOUNT
    // returns -ENODEV cleanly instead of reading a cache-partition
    // superblock past the end of the RAM-backed stub image.
    adrp x0, g_mmc_stub_base
    add x0, x0, :lo12:g_mmc_stub_base
    movz x1, #0x4600, lsl #16        // 0x46000000
    str x1, [x0]
#endif

#ifdef STAGE2_BOOT_SELFTEST
    // Stage-2 boot-wiring acceptance (#105, make stage2bootelf): point
    // the QEMU MMC stub at the harness-loaded GPT disk (0x46000000) so
    // the boot-time load_stage2_from_cache below finds 'cache', verifies
    // the stage-2 blob CRC and jumps to it (valid image -> payload runs)
    // or falls back to the built-in payload (corrupt image -> shell).
    adrp x0, g_mmc_stub_base
    add x0, x0, :lo12:g_mmc_stub_base
    movz x1, #0x4600, lsl #16        // 0x46000000
    str x1, [x0]
#endif

// Try to load stage-2 from cache partition (wired after platform_init
// below, once MMC/GPT are reachable; every failure falls through to the
// built-in payload, so this is a no-op on plain QEMU boots).

// Platform-specific init (both boards publish their board tables here;
// MT6795 additionally probes the LK framebuffer and renders, QEMU is a
// no-MMIO stub preserving the fb_set_mode fake-FB path).
// Time-source selection happens in timer_init (hal/timer_hal.S):
// CNTPCT_EL0 is frozen on MT6795 hardware (UDELTA=0 probes,
// 2026-12-10), so udelay/uptime fall back to PMCCNTR there. The
// APGPT probe series (0x10008000; CUR never counted, TVAL write
// read back 0x10) was removed once PMD proved the PMU counter ticks.
bl platform_init

// ---- Early boot visual diagnostic (no UART on hardware) ----
// Draws a colored stripe at each major boot stage so a photo of the
// panel shows exactly how far the kernel got. Red=platform_init,
// Green=load_stage2_from_cache, Blue=expdb_init. Each marker is
// independent: if a stripe is missing, the kernel hung before it.
#ifdef PLATFORM_MT6795
    mov x0, #0
    bl gui_fb_init                  // x0 = fb_base
    mov x24, x0                     // x24 = fb base (preserved across markers)
    cbz x24, 999f                   // no fb, skip all diagnostics
    // Marker 1: after platform_init — red stripe at Y=100
    mov x0, x24
    bl gui_fb_set_base
    mov x0, #0
    mov x1, #100
    mov x2, #1440
    mov x3, #32
    movz w4, #0x00FF
    movk w4, #0xFF00, lsl #16       // 0xFF0000FF
    bl gui_fb_draw_rect
    bl gui_fb_flush
999:
#endif

#if defined(PLATFORM_MT6795) && defined(MMC_STAGE_NOTES)
    // TMODE diag (#105/#137): prove timer source selection + PMU
    // liveness in situ before the loader runs. PMD = PMCCNTR delta
    // and CD = CNTPCT delta over the same ~2M-iteration spin. The
    // repaint makes the line visible even if the loader then hangs.
    adr x0, msg_tmode
    bl uart_puts
    adrp x0, g_timer_use_pmu
    add x0, x0, :lo12:g_timer_use_pmu
    ldr x0, [x0]
    bl uart_puthex_min
    adr x0, msg_tmode_pmd
    bl uart_puts
    mrs x9, pmccntr_el0
    mrs x11, cntpct_el0
    movz x10, #0x8480
    movk x10, #0x001E, lsl #16        // 2,000,000 spin iterations
tmode_spin:
    subs x10, x10, #1
    b.ne tmode_spin
    mrs x0, pmccntr_el0
    sub x0, x0, x9
    bl uart_puthex_min
    adr x0, msg_tmode_cd
    bl uart_puts
    mrs x0, cntpct_el0
    sub x0, x0, x11
    bl uart_puthex_min
    adr x0, msg_stage2_crlf
    bl uart_puts
    bl fb_ui_render                   // repaint so the tile shows it live
#endif

// --- S2_MARK: direct-to-frontbuffer stage marker (MT6795 diag #105) ---
// Draws a magenta strip + label straight into the LK front buffer and
// pulses the display, bypassing both the console ring capture and the
// backbuffer repaint. Used to localise on-device hangs/failures in the
// stage-2 loader path (no UART on hardware; panel is the only channel).
// Clobbers x0-x6, x9-x11, x20; preserves x19 (loader result).
.macro S2_MARK label, yy
    mov x0, #0
    bl gui_fb_init
    mov x20, x0
    cbz x20, 991f
    mov x0, x20
    bl gui_fb_set_base
    mov x0, #24
    mov x1, #\yy
    mov x2, #920
    mov x3, #120
    movz w4, #0x00FF
    movk w4, #0xFFFF, lsl #16        // magenta strip 0xFFFF00FF
    bl gui_fb_draw_rect
    mov x0, #40
    mov x1, #\yy + 30
    adr x2, \label
    movz w3, #0
    movk w3, #0xFF00, lsl #16        // black text 0xFF000000
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    bl gui_fb_flush
991:
.endm

// Stage-2 load attempt (#105): locate 'cache' via GPT (mmc_init +
// gpt_init inside), CRC-verify the blob, and jump to its entry on
// success. Any failure (no GPT/cache, short read, bad header/bounds/CRC)
// falls through to the built-in payload below — the pre-#105 boot path
// is preserved exactly, plus one UART line either way.
// Gated to MT6795 + the QEMU acceptance build: plain QEMU boots must
// not probe the stub disk at boot (test_expdb_phase2's sparse RAM GPT
// image has a 'cache' entry millions of sectors past the loaded file,
// and a stub read there computes an address beyond RAM and aborts).
#if defined(PLATFORM_MT6795) || defined(STAGE2_BOOT_SELFTEST)
#if defined(PLATFORM_MT6795) && defined(S2_MARKERS)
    adrp x0, g_mmc_markers_on        // enable mmc_stage_marker draws
    add x0, x0, :lo12:g_mmc_markers_on
    mov x1, #1
    str x1, [x0]
    S2_MARK msg_m1, 2040             // strip: if this never shows, the
#endif                               // loader call itself hung (mmc_init)
bl load_stage2_from_cache
mov x19, x0                        // result: entry PC or -1 (x19 free here)

// ---- Marker 2: after load_stage2_from_cache — green stripe at Y=140 ----
#ifdef PLATFORM_MT6795
    mov x0, #140
    movz w1, #0xFF00
    movk w1, #0x00FF, lsl #16       // 0xFF00FF00 green
    bl fb_stripe_early
#endif
#if defined(PLATFORM_MT6795) && defined(S2_MARKERS)
    S2_MARK msg_m2, 2040             // strip: loader returned; if this
#endif                               // shows but M3 never does, fb_ui_render hung
// Boot-console diagnostics (#105 on-device): hardware has no UART
// console access, and the dashboard first paints inside
// platform_init — so print the failing loader/MMC stage here and
// force a repaint (MT6795 only) to make the tile show it.
adr x0, msg_s2diag_r
bl uart_puts
mov x0, x19
bl uart_puthex_min
adr x0, msg_s2diag_f
bl uart_puts
adrp x0, g_s2_fail_stage
add x0, x0, :lo12:g_s2_fail_stage
ldr x0, [x0]
bl uart_puthex_min
adr x0, msg_stage2_crlf
bl uart_puts
adr x0, msg_mmcdiag_1
bl uart_puts
adrp x0, g_mmc_init_stage
add x0, x0, :lo12:g_mmc_init_stage
ldr x0, [x0]
bl uart_puthex_min
adr x0, msg_mmcdiag_2
bl uart_puts
adrp x0, g_mmc_last_error
add x0, x0, :lo12:g_mmc_last_error
ldr x0, [x0]
and x0, x0, #0xFFFF                // errno as e.g. ff92 (-110 ETIMEDOUT)
bl uart_puthex_min
adr x0, msg_stage2_crlf
bl uart_puts
adr x0, msg_mmcdiag_3
bl uart_puts
adrp x0, g_mmc_diag_hclk
add x0, x0, :lo12:g_mmc_diag_hclk
ldr x0, [x0]
bl uart_puthex_min
adr x0, msg_mmcdiag_4
bl uart_puts
adrp x0, g_mmc_diag_aux
add x0, x0, :lo12:g_mmc_diag_aux
ldr x0, [x0]
bl uart_puthex_min
adr x0, msg_stage2_crlf
bl uart_puts
adr x0, msg_mmcdiag_5
bl uart_puts
adrp x0, g_mmc_diag_cfg
add x0, x0, :lo12:g_mmc_diag_cfg
ldr x0, [x0]
bl uart_puthex_min
adr x0, msg_mmcdiag_6
bl uart_puts
adrp x0, g_mmc_diag_sts
add x0, x0, :lo12:g_mmc_diag_sts
ldr x0, [x0]
bl uart_puthex_min
adr x0, msg_stage2_crlf
bl uart_puts
#ifdef PLATFORM_MT6795
bl fb_ui_render                    // repaint dashboard incl. console tile
#endif
#if defined(PLATFORM_MT6795) && defined(S2_MARKERS)
    // M3: render returned. Redraw result + diag values direct-to-front
    // (independent of console capture) so one photo shows everything.
    S2_MARK msg_m3, 2040
    mov x0, #460
    mov x1, #2070
    mov x2, x19
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    mov w6, #16
    bl gui_fb_draw_hex
    S2_MARK msg_v_f, 2180
    mov x0, #100
    mov x1, #2210
    adrp x2, g_s2_fail_stage
    add x2, x2, :lo12:g_s2_fail_stage
    ldr x2, [x2]
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    mov w6, #2
    bl gui_fb_draw_hex
    mov x0, #200
    mov x1, #2210
    adr x2, msg_v_st
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    mov x0, #290
    mov x1, #2210
    adrp x2, g_mmc_init_stage
    add x2, x2, :lo12:g_mmc_init_stage
    ldr x2, [x2]
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    mov w6, #2
    bl gui_fb_draw_hex
    mov x0, #390
    mov x1, #2210
    adr x2, msg_v_rc
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    mov x0, #470
    mov x1, #2210
    adrp x2, g_mmc_last_error
    add x2, x2, :lo12:g_mmc_last_error
    ldr x2, [x2]
    and x2, x2, #0xFFFF
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    mov w6, #4
    bl gui_fb_draw_hex
    S2_MARK msg_v_clk, 2320
    mov x0, #140
    mov x1, #2350
    adrp x2, g_mmc_diag_hclk
    add x2, x2, :lo12:g_mmc_diag_hclk
    ldr x2, [x2]
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    mov w6, #8
    bl gui_fb_draw_hex
    mov x0, #360
    mov x1, #2350
    adr x2, msg_v_aux
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    mov x0, #460
    mov x1, #2350
    adrp x2, g_mmc_diag_aux
    add x2, x2, :lo12:g_mmc_diag_aux
    ldr x2, [x2]
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    mov w6, #8
    bl gui_fb_draw_hex
    S2_MARK msg_v_cfg, 2460
    mov x0, #140
    mov x1, #2490
    adrp x2, g_mmc_diag_cfg
    add x2, x2, :lo12:g_mmc_diag_cfg
    ldr x2, [x2]
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    mov w6, #8
    bl gui_fb_draw_hex
    mov x0, #360
    mov x1, #2490
    adr x2, msg_v_sts
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    bl gui_fb_draw_text
    mov x0, #460
    mov x1, #2490
    adrp x2, g_mmc_diag_sts
    add x2, x2, :lo12:g_mmc_diag_sts
    ldr x2, [x2]
    movz w3, #0
    movk w3, #0xFF00, lsl #16
    mov w4, #0
    mov w5, #3
    mov w6, #8
    bl gui_fb_draw_hex
    bl gui_fb_flush
#endif
cmp x19, #0
b.lt stage2_boot_fallback
adr x0, msg_stage2_jump
bl uart_puts
mov x0, x19
bl uart_puthex
adr x0, msg_stage2_crlf
bl uart_puts
br x19
stage2_boot_fallback:
adr x0, msg_stage2_fb
bl uart_puts
#endif

// Persistent expdb log (#108): locate the ring via GPT and scan it so
// logging resumes where the last boot stopped, then record this boot
// stage. Best-effort on every platform: without a GPT/expdb partition
// (plain QEMU boots) expdb_init fails fast and expdb_log_str just
// bumps the dropped counter — UART remains the log channel.

// ---- Marker 3: before expdb_init — blue stripe at Y=180 ----
#ifdef PLATFORM_MT6795
    mov x0, #180
    movz w1, #0x0000
    movk w1, #0xFF00, lsl #16       // 0xFF0000FF blue
    bl fb_stripe_early
#endif

bl expdb_init
mov x0, #3                         // EXPDB_LVL_INFO
adr x1, msg_expdb_boot_comp
adr x2, msg_expdb_boot
bl expdb_log_str
// ---- LED heartbeat bring-up (Phase 1 "Hello silicon") ----
// Initialize LED GPIO for visible heartbeat debug output beyond UART.
bl led_init
bl led_heartbeat

// ---- Scheduler bring-up (issue #24) ----
// Initialize the scheduler (main/idle = task 0).
bl sched_init
mov x0, #3                         // EXPDB_LVL_INFO (#108 boot stages)
adr x1, msg_expdb_sched_comp
adr x2, msg_expdb_sched
bl expdb_log_str

#ifdef SMP_BRINGUP
    // SMP bring-up image (issue #25): start the secondaries via PSCI CPU_ON,
    // let them report their MPIDR and park, then park the boot CPU. The
    // scheduler stays single-core, so this image does not enter the shell.
    bl smp_init
    b park_main
#endif

#ifdef EL0_SELFTEST
    // EL0 acceptance image (#51): create one user task, enable IRQs and hand
    // the CPU to it. The idle loop below keeps yielding so a user task that
    // yields or sleeps is scheduled again.
    msr daifclr, #2
    bl el0_selftest_setup
    bl task_yield
    b el0_idle
#endif

#ifdef PREREQ_SELFTEST
    msr daifclr, #2
    bl prereq_selftest_setup
    bl task_yield
    b park_main
#endif

#ifdef LLM_SELFTEST
    bl llm_launch_daemon
    adr x0, llm_selftest
    mov x1, #0
    bl task_create
    msr daifclr, #2
    bl task_yield
    b park_main
#endif

#ifdef EXEC_SELFTEST
    // Flat-binary loader acceptance (#52): load the embedded image (after a
    // deliberately corrupted copy is rejected), then hand the CPU to it. The
    // idle loop keeps the scheduler alive after the process exits.
    msr daifclr, #2
    bl flat_selftest
    bl task_yield
    b exec_idle
#endif

#ifdef INIT_SELFTEST
    // init-as-PID-1 acceptance (#53): launch the embedded EL0 init as task
    // 1 (verified inside init_selftest_setup), then idle-yield so the
    // supervisor loop can spawn, wait on and restart its services.
    msr daifclr, #2
    bl init_selftest_setup
    bl task_yield
    b init_idle
#endif

#ifdef IRQ_SELFTEST
    // Unknown/spurious IRQ acceptance (#22): mask the timer, inject an SGI
    // (INTID 0, not handled by the dispatcher), and confirm exactly one
    // interrupt is delivered, counted and EOId. If the handler locked up on an
    // unexpected ID, the udelay and the PASS line would never print.
    msr daifclr, #2
    mov x0, #30
    bl gic_disable_irq              // stop the timer from adding to the count
    adrp x9, g_irq_counter
    add x9, x9, :lo12:g_irq_counter
    ldr x19, [x9]                   // count before
    mov x0, #0
    mov x1, #0x40
    bl gic_route                    // enable SGI 0
    mov x0, #0
    bl gic_trigger_sgi              // raise SGI 0 on CPU0
    mov x0, #20000
    bl udelay                       // 20 ms
    adrp x9, g_irq_counter
    add x9, x9, :lo12:g_irq_counter
    ldr x20, [x9]                   // count after
    sub x21, x20, x19               // delivered interrupts
    mov x0, #30
    mov x1, #0x40
    bl gic_route                    // restore the timer PPI

    adr x0, msg_irqst
    bl uart_puts
    mov x0, x21
    bl uart_putdec
    adr x0, msg_irqst_tail
    bl uart_puts
    cmp x21, #1
    b.ne 1f
    adr x0, msg_irqst_ok
    bl uart_puts
    b park_main
1:
    adr x0, msg_irqst_fail
    bl uart_puts
    b park_main
#elif defined(CORE_SELFTEST)
    // Core acceptance self-test (#23 timer, #24 scheduler). IRQs must be on
    // for the tick counter and for sleep/wake.
    msr daifclr, #2
    bl timer_tick_test
#ifdef TIMER_SOAK
    b park_main
#endif
    bl sched_selftest_setup
    b sched_idle
#elif defined(SCHED_DEMO)
    // T1/T2 demo (issue #24 acceptance): two kernel threads alternate.
    adr x0, task1_entry
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #8, lsl #12            // task 1 kernel stack (32768)
    bl task_create

    // Early-boot sleep regression (2026-12-17 hardware no-boot): call
    // task_sleep while IRQs are STILL masked. Without task_sleep's
    // fallback this parks the only runnable path in the idle wfi (no
    // timer tick => no sched_wake), the T1/T2 lines never print, and
    // test_sched part 1 times out. With the udelay fallback it prints
    // SLPGUARD and boot continues.
    adr x0, msg_sleepguard
    bl uart_puts
    mov x0, #2
    bl task_sleep

    adr x0, task2_entry
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #16, lsl #12           // task 2 kernel stack (65536)
    bl task_create

    // Unmask IRQs before the first yield so the tasks run with the generic
    // timer (PPI 30) enabled. The IRQ handler ticks/re-arms and returns to the
    // same task; it does not switch tasks (issue #96). Keep D/A/F masked.
    msr daifclr, #2

    // Yield to task 1 so tasks 1 and 2 alternate.
    bl task_yield

    // Expdb log: entering idle loop
    mov x0, #3
    adr x1, msg_expdb_park_comp
    adr x2, msg_expdb_park
    bl expdb_log_str
    b park_main
#elif defined(SYNC_SELFTEST)
    // Sync primitive self-test (issue #171): atomic ops, spinlocks, mutex, sem.
    // Create a dummy task 1 so the scheduler has someone to run while task 0
    // sleeps in sem_wait. Without it, task_sleep parks the only task and the
    // timer ISR's sched_wake can't get the CPU back from the idle WFI.
    adr x0, dummy_task1
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #16, lsl #12
    bl task_create
    msr daifclr, #2                      // unmask IRQs (I bit) for the test
    bl sync_selftest
    // Expdb log: entering idle loop
    mov x0, #3
    adr x1, msg_expdb_park_comp
    adr x2, msg_expdb_park
    bl expdb_log_str
    b park_main

// Dummy task 1: just spins and yields so the scheduler never idles.
dummy_task1:
1:
#ifndef SYNC_SELFTEST
    adr x0, msg_dummy1
    bl uart_puts
#endif
    bl task_yield
    b 1b
#else
    // Default: interactive shell (issue #26). Enable the UART RX interrupt and
    // route it, then run the shell as task 1; task 0 becomes the idle task.
#if defined(SHELL_POLLED) || defined(UART_MT6795)
    // Polled RX: uart_getc_nb falls back to the hardware FIFO.
    // 0 = disabled sentinel, preserved through the board-agnostic path.
    // MT6795 always boots polled: the device has no UART cable and its
    // floating RX pin raises continuous RX interrupts that storm-starve
    // the shell (keypad poll runs in the same loop). QEMU keeps IRQ mode.
    mov x0, #0
#else
    // Board IRQ table (Phase 2): MT6795 UART0 INTID 123 (stock DTB
    // AP_UART0 SPI 91 + 32, #111) / QEMU PL011 INTID 33 (SPI 1 + 32),
    // returned in x0 and stored to g_board_uart_intid by the hook.
    bl board_irq_init
#endif
    // Boot-stage expdb logs (#108 pattern): shell bring-up milestones.
    // These MMC writes also pace early shell bring-up on MT6795 hardware
    // (kernshell boots without them intermittently never reached the
    // keypad poll loop; with them, MK0->MK2->readline is deterministic).
    // NOTE: x0 holds board_irq_init's INTID for uart_rx_init — preserve it
    // across the log call (clobbering it routes SGI3 and faults on QEMU).
    stp x0, xzr, [sp, #-16]!
    mov x0, #3
    adr x1, msg_mk_comp
    adr x2, msg_mk_preuart
    bl expdb_log_str
    ldp x0, xzr, [sp], #16
    bl uart_rx_init
    mov x0, #3
    adr x1, msg_mk_comp
    adr x2, msg_mk_postuart
    bl expdb_log_str

    adr x0, shell_entry
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #8, lsl #12            // task 1 kernel stack (32768)
    bl task_create
    mov x0, #3
    adr x1, msg_mk_comp
    adr x2, msg_mk_postcreate
    bl expdb_log_str

    // AI runtime supervisor task (#56): owns the LLM daemon lifecycle
    // (spawn/respawn) in parallel with the shell, never blocking it.
    adr x0, ai_supervisor_entry
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #16, lsl #12           // task 2 kernel stack (32768)
    bl task_create
    mov x0, #3
    adr x1, msg_expdb_shell_comp
    adr x2, msg_expdb_shell
    bl expdb_log_str

    msr daifclr, #2
    bl task_yield

    // Expdb log: entering idle loop
    mov x0, #3
    adr x1, msg_expdb_park_comp
    adr x2, msg_expdb_park
    bl expdb_log_str
    b park_main
#endif

// Park main/idle: yield cleanly if tasks became ready, else wfi.
park_main:
    bl task_yield
    wfi
    b park_main

#ifdef CORE_SELFTEST
// Idle loop for the self-test: dispatch a woken task, then wait for the timer.
sched_idle:
    bl task_yield
    wfi
    b sched_idle
#endif

#ifdef EL0_SELFTEST
// Idle loop for the EL0 test: task 0 is IDLE, so each task_yield dispatches a
// READY user task; wfi parks until the timer wakes a sleeper.
el0_idle:
    bl task_yield
    wfi
    b el0_idle
#endif

#ifdef EXEC_SELFTEST
// Idle loop for the loader test: same pattern as el0_idle.
exec_idle:
    bl task_yield
    wfi
    b exec_idle
#endif

#ifdef INIT_SELFTEST
// Idle loop for the init test: keep yielding so PID 1 can run and wake.
init_idle:
    bl task_yield
    wfi
    b init_idle
#endif

.section .rodata
msg_boot:
.asciz "AINAOS boot/start.S v0.1 — entry OK\r\n"
msg_v01:
.asciz "AINAOS v0.1\r\n"
msg_expdb_boot_comp:
.asciz "boot"
msg_expdb_boot:
.asciz "AINAOS boot: platform_init done"
msg_expdb_sched_comp:
.asciz "sched"
msg_expdb_sched:
.asciz "AINAOS boot: scheduler initialised"
msg_expdb_shell_comp:
.asciz "shell"
msg_expdb_shell:
.asciz "AINAOS boot: shell task created"
msg_expdb_park_comp:
.asciz "park"
msg_expdb_park:
.asciz "AINAOS boot: entering idle loop"
msg_mk_comp:
.asciz "boot"
msg_mk_preuart:
.asciz "AINAOS boot: shell bring-up (pre uart_rx_init)"
msg_mk_postuart:
.asciz "AINAOS boot: uart_rx_init done"
msg_mk_postcreate:
.asciz "AINAOS boot: shell task created"
msg_stage2_jump:
.asciz "AINAOS stage2: jumping to entry=0x"
msg_stage2_fb:
.asciz "AINAOS stage2: fallback to built-in payload\r\n"
msg_stage2_crlf:
.asciz "\r\n"
msg_s2diag_r:
.asciz "S2DIAG r="
msg_udelta:
.asciz "UDELTA="
msg_pmd:
.asciz "PMD="
msg_g0:
.asciz "G0="
msg_g4:
.asciz "G4="
msg_g8:
.asciz "G8="
msg_gd:
.asciz "GD="
msg_vt:
.asciz "VT="
msg_va:
.asciz "VA="
msg_vb:
.asciz "VB="
msg_vd:
.asciz "VD="
msg_pct:
.asciz "PCT="
msg_pcfg:
.asciz "PCFG="
msg_psts:
.asciz "PSTS="
msg_s2diag_f:
.asciz " f="
msg_mmcdiag_1:
.asciz "MMCD st="
msg_mmcdiag_2:
.asciz " rc="
msg_mmcdiag_3:
.asciz "MMC2 clk="
msg_mmcdiag_4:
.asciz " aux="
msg_mmcdiag_5:
.asciz "MMC3 cfg="
msg_mmcdiag_6:
.asciz " sts="
msg_tmode:
.asciz "TMODE="
msg_tmode_pmd:
.asciz " PMD="
msg_tmode_cd:
.asciz " CD="
msg_m1:
.asciz "M1 pre-loader"
msg_m2:
.asciz "M2 post-loader"
msg_m3:
.asciz "M3 post-render r="
msg_v_f:
.asciz "F="
msg_v_st:
.asciz "ST="
msg_v_rc:
.asciz "RC="
msg_v_clk:
.asciz "CLK="
msg_v_aux:
.asciz "AUX="
msg_v_cfg:
.asciz "CFG="
msg_v_sts:
.asciz "STS="

.section .bss
.align 12
g_mpidr:
.zero 8
.global g_dtb_addr
g_dtb_addr:
.zero 8

.section .text
msg_sleepguard:
.asciz "SLPGUARD "
.align 2                           // keep branch targets word-aligned after the string

msg_t1:
.asciz "T1 "

msg_t2:
.asciz "T2 "

task1_entry:
1:
adr x0, msg_t1
bl uart_puts
bl task_yield
b 1b

task2_entry:
1:
adr x0, msg_t2
bl uart_puts
bl task_yield
b 1b

// --------------------------------------------------------------------------
// Sync primitive self-test (issue #171): atomic ops, spinlocks, mutex, sem.
// --------------------------------------------------------------------------
// Lock-state constants (mirror kernel/sync.S). Defined here before use:
// gas forward-references to .equ symbols are fragile, so keep these local.
.equ SPINLOCK_UNLOCKED, 0
.equ SPINLOCK_LOCKED,   1
.equ MUTEX_UNLOCKED,    0
.equ MUTEX_LOCKED,      1

.section .text
.align 4
.type sync_selftest, @function
sync_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adr x0, msg_sync
    bl uart_puts

    // Test 1: atomic_store / atomic_load. Convention: x0 = ptr.
    adrp x0, g_sync_test_val
    add x0, x0, :lo12:g_sync_test_val
    mov x1, #42
    bl atomic_store                   // atomic_store(ptr, 42)
    adrp x0, g_sync_test_val
    add x0, x0, :lo12:g_sync_test_val
    bl atomic_load                    // atomic_load(ptr) -> x0
    cmp x0, #42
    b.ne sync_fail
    adr x0, msg_sync_ok1
    bl uart_puts

    // Test 2: atomic_fetch_add(ptr, 1) -> old value.
    adrp x0, g_sync_test_val
    add x0, x0, :lo12:g_sync_test_val
    mov x1, #1
    bl atomic_fetch_add               // returns old value in x0
    cmp x0, #42                       // should return 42 (old value)
    b.ne sync_fail
    adrp x0, g_sync_test_val
    add x0, x0, :lo12:g_sync_test_val
    bl atomic_load                    // atomic_load(ptr)
    cmp x0, #43                       // should now be 43
    b.ne sync_fail
    adr x0, msg_sync_ok2
    bl uart_puts

    // Test 3: test-and-set spinlock on a fresh lock. x0 = lock ptr.
    adrp x0, g_sync_spinlock
    add x0, x0, :lo12:g_sync_spinlock
    bl spin_lock                      // spin_lock(&g_sync_spinlock)
    // Check if lock was actually acquired by reading it
    ldr w1, [x0]
    cmp w1, #SPINLOCK_LOCKED
    b.ne sync_fail
    bl spin_unlock                    // spin_unlock(&g_sync_spinlock)
    ldr w1, [x0]
    cbnz w1, sync_fail                // must be unlocked again
    adr x0, msg_sync_ok3
    bl uart_puts

    // Test 4: mutex lock/unlock on a fresh (zeroed) mutex. x0 = mutex ptr.
    adrp x0, g_sync_mutex
    add x0, x0, :lo12:g_sync_mutex
    bl mutex_lock
    ldr w1, [x0]
    cmp w1, #MUTEX_LOCKED
    b.ne sync_fail
    bl mutex_unlock
    ldr w1, [x0]
    cbnz w1, sync_fail
    adr x0, msg_sync_ok4
    bl uart_puts

    // Test 5: semaphore. init(2) -> wait x2 -> count 0 -> post -> wait succeeds.
    adr x0, msg_sync_test5
    bl uart_puts
    adrp x19, g_sync_sem
    add x19, x19, :lo12:g_sync_sem
    // Check raw value BEFORE init
    ldr x20, [x19]                       // save sem value in callee-saved x20
    adr x0, msg_sync_raw
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_nl
    bl uart_puts
    // Print semaphore pointer
    adr x0, msg_sync_ptr
    bl uart_puts
    mov x0, x19
    bl uart_puthex
    adr x0, msg_nl
    bl uart_puts
    mov x0, x19           // x0 = semaphore pointer
    mov x1, #2            // x1 = initial count
    bl sem_init
    // Check initial value
    ldr x20, [x19]                       // reload sem value into x20
    adr x0, msg_sync_init
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_nl
    bl uart_puts
    cmp x20, #2                       // must be 2 (was set by sem_init)
    b.ne sync_fail                // exact value check
    // sem value should be 2
    mov x0, x19
    bl sem_wait                       // 2 -> 1
    adr x0, msg_sync_wait1
    bl uart_puts
    ldr x20, [x19]                     // save sem value in callee-saved x20
    adr x0, msg_sync_after1
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_nl
    bl uart_puts
    cbz x20, sync_fail                // must be 1, not 0
    // sem value should be 1
    mov x0, x19
    bl sem_wait                       // 1 -> 0
    adr x0, msg_sync_wait2
    bl uart_puts
    ldr x20, [x19]                     // save sem value in callee-saved x20
    adr x0, msg_sync_after2
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_nl
    bl uart_puts
    cbnz x20, sync_fail               // must be 0 now (fail if nonzero)
    // sem value should be 0
    mov x0, x19
    bl sem_post                       // 0 -> 1
    adr x0, msg_sync_post
    bl uart_puts
    ldr x20, [x19]                     // save sem value in callee-saved x20
    adr x0, msg_sync_after_post
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_nl
    bl uart_puts
    cmp x20, #1                       // must be 1
    b.ne sync_fail
    mov x0, x19
    bl sem_wait                       // 1 -> 0 (succeeds)
    adr x0, msg_sync_wait3
    bl uart_puts
    ldr x20, [x19]                     // save sem value in callee-saved x20
    adr x0, msg_sync_after3
    bl uart_puts
    mov x0, x20
    bl uart_puthex
    adr x0, msg_nl
    bl uart_puts
    cbnz x20, sync_fail               // must be 0 (fail if nonzero)
    adr x0, msg_sync_ok5
    bl uart_puts

    adr x0, msg_sync_pass
    bl uart_puts
    b sync_exit
sync_fail:
    adr x0, msg_sync_fail
    bl uart_puts
sync_exit:
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_sync:
.asciz "SYNC-TEST "
msg_sync_ok1:
.asciz "atomic ok "
msg_sync_ok2:
.asciz "fetch_add ok "
msg_sync_ok3:
.asciz "spinlock ok "
msg_sync_ok4:
.asciz "mutex ok "
msg_sync_ok5:
.asciz "sem ok "
msg_sync_test5:
.asciz "sem_test "
msg_sync_wait1:
.asciz "wait1 "
msg_sync_wait2:
.asciz "wait2 "
msg_sync_post:
.asciz "post "
msg_sync_wait3:
.asciz "wait3 "
msg_sync_init:
.asciz "init "
msg_sync_after1:
.asciz "aft1 "
msg_sync_after2:
.asciz "aft2 "
msg_sync_after_post:
.asciz "aftP "
msg_sync_after3:
.asciz "aft3 "
msg_sync_raw:
.asciz "raw "
msg_sync_ptr:
.asciz "ptr "
msg_nl:
.asciz "\r\n"
msg_sync_pass:
.asciz "PASS\r\n"
msg_sync_fail:
.asciz "FAIL\r\n"
msg_dummy1:
.asciz "D1 "

.section .bss
.align 4
.global g_sync_test_val
g_sync_test_val:
    .zero 8
.align 4
.global g_sync_spinlock
g_sync_spinlock:
    .zero 4
.align 4
.global g_sync_mutex
g_sync_mutex:
    .zero 4
.align 4
.global g_sync_sem
g_sync_sem:
    .zero 8

.section .bss
.align 12
.global __stack_space
.global __stack_top
__stack_space:
#if defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
// AINA-FS runs on this early-boot stack in the self-test build and its
// helpers allocate 4 KiB block buffers on the stack (nested), so the
// default 4 KiB stack would overflow into adjacent .bss/.data.
.skip 65536
#else
.skip 4096
#endif
__stack_top:

#ifdef FAULT_SELFTEST
// ---- fault decoder self-test (issue #21) -------------------------------
// Only built with -DFAULT_SELFTEST (make faultelf). It exercises the pure
// decoder on synthetic ESRs, then the guarded peek/poke recovery, then takes
// one real data abort so the full dump path (decode + symbols + unwind) runs.
.section .text
.type fault_selftest, @function
fault_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adr x0, msg_st_begin
    bl uart_puts

    adrp x19, st_esrs
    add x19, x19, :lo12:st_esrs
    mov x20, #8
1:
    ldr x0, [x19], #8
    bl fault_describe
    subs x20, x20, #1
    b.ne 1b

    adr x0, msg_st_decode_ok
    bl uart_puts

    // Guarded read of an address outside the 39-bit VA: must recover, not panic.
    movz x1, #0x0080, lsl #32
    bl peek
    adrp x9, g_fault_status
    add x9, x9, :lo12:g_fault_status
    ldr x19, [x9]
    str xzr, [x9]
    adr x0, msg_st_peek
    bl uart_puts
    mov x0, x19
    bl uart_puthex
    adr x0, msg_st_crlf
    bl uart_puts

    // Guarded write to the same address: must return 1 and keep running.
    movz x1, #0x0080, lsl #32
    mov x2, #0x41
    bl poke
    adrp x9, g_fault_status
    add x9, x9, :lo12:g_fault_status
    ldr x19, [x9]
    str xzr, [x9]
    adr x0, msg_st_poke
    bl uart_puts
    mov x0, x19
    bl uart_puthex
    adr x0, msg_st_crlf
    bl uart_puts

    adr x0, msg_st_guarded
    bl uart_puts

    // Unguarded fault from a framed function: the dump must name it.
    bl fault_selftest_trigger

    adr x0, msg_st_no_fault
    bl uart_puts
    ldp x29, x30, [sp], #16
    ret

.type fault_selftest_trigger, @function
fault_selftest_trigger:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    movz x1, #0x0080, lsl #32
    ldr x0, [x1]
    ldp x29, x30, [sp], #16
    ret

.section .rodata
.align 3
st_esrs:
    .quad 0x0000000096000047   // data abort same EL, write, translation L3
    .quad 0x000000009600000f   // data abort same EL, read, permission L3
    .quad 0x0000000096000021   // data abort same EL, alignment
    .quad 0x0000000096000000   // data abort same EL, address size L0
    .quad 0x000000009600000b   // data abort same EL, access flag L3
    .quad 0x0000000086000007   // instruction abort same EL, translation L3
    .quad 0x0000000056000000   // SVC (AArch64) #0
    .quad 0x0000000000000000   // undefined instruction

msg_st_begin:
    .asciz "FAULT-SELFTEST: decode table\r\n"
msg_st_decode_ok:
    .asciz "FAULT-SELFTEST: decode ok\r\n"
msg_st_peek:
    .asciz "FAULT-SELFTEST: peek status=0x"
msg_st_poke:
    .asciz "FAULT-SELFTEST: poke status=0x"
msg_st_guarded:
    .asciz "FAULT-SELFTEST: guarded ok\r\n"
msg_st_no_fault:
    .asciz "FAULT-SELFTEST: FAIL (no fault taken)\r\n"
msg_st_crlf:
    .asciz "\r\n"
#endif

#ifdef IRQ_SELFTEST
// ---- unknown/spurious IRQ self-test messages (#22) ----------------------
.section .rodata
msg_irqst:
    .asciz "IRQ-SELFTEST: unknown-ID count="
msg_irqst_tail:
    .asciz "\r\n"
msg_irqst_ok:
    .asciz "IRQ-SELFTEST: PASS (unknown IRQ delivered and EOId)\r\n"
msg_irqst_fail:
    .asciz "IRQ-SELFTEST: FAIL (unexpected count)\r\n"
#endif

#ifdef CORE_SELFTEST
// ---- core acceptance self-test (#23 timer, #24 scheduler) ---------------
// Built with -DCORE_SELFTEST (make coreelf). Two kernel tasks:
//   - hold distinct values in x19-x28 across 500 cooperative switches,
//   - verify uptime never goes backwards across a switch,
//   - sleep 50 ms and verify the timer IRQ woke them.
// The last one prints the task table and PASS/FAIL.
.section .bss
.align 8
g_sched_remaining:
    .zero 8
.align 8
g_sched_fail:
    .zero 8

.section .text
.global sched_selftest_setup
.type sched_selftest_setup, @function
sched_selftest_setup:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adr x0, stress_task_a
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #8, lsl #12            // task 1 kernel stack (32768)
    bl task_create

    adr x0, stress_task_b
    adrp x1, task_stacks
    add x1, x1, :lo12:task_stacks
    add x1, x1, #16, lsl #12           // task 2 kernel stack (65536)
    bl task_create

    adrp x9, g_sched_remaining
    add x9, x9, :lo12:g_sched_remaining
    mov x10, #2
    str x10, [x9]

    adrp x9, g_sched_fail
    add x9, x9, :lo12:g_sched_fail
    str xzr, [x9]

    bl task_dump                     // both tasks READY, used=0

    ldp x29, x30, [sp], #16
    ret

stress_task_a:
    mov x0, #1
    b stress_task_common

stress_task_b:
    mov x0, #2
    b stress_task_common

// x0 = task id. Frame: [sp,#0]=id [sp,#8]=iters [sp,#16]=fail [sp,#24]=t0
.type stress_task_common, @function
stress_task_common:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #64
    str x0, [sp, #0]
    str xzr, [sp, #16]

    // Pattern: x19..x28 = 0xDEADBEEF00000000 + id + n
    movz x10, #0xBEEF
    movk x10, #0xDEAD, lsl #16
    lsl x10, x10, #32
    add x19, x10, x0
    add x20, x19, #1
    add x21, x20, #1
    add x22, x21, #1
    add x23, x22, #1
    add x24, x23, #1
    add x25, x24, #1
    add x26, x25, #1
    add x27, x26, #1
    add x28, x27, #1

    mov x9, #500
    str x9, [sp, #8]
    bl timer_uptime_ns
    str x0, [sp, #24]

stress_loop:
    bl task_yield

    // Verify x19..x28 survived the switch. On mismatch, x11 records which
    // register failed so the failure is diagnosable.
    ldr x9, [sp, #0]
    movz x10, #0xBEEF
    movk x10, #0xDEAD, lsl #16
    lsl x10, x10, #32
    add x10, x10, x9                 // expected x19
    cmp x19, x10
    b.eq 10f
    mov x11, #19
    b stress_fail
10:
    add x10, x10, #1
    cmp x20, x10
    b.eq 11f
    mov x11, #20
    b stress_fail
11:
    add x10, x10, #1
    cmp x21, x10
    b.eq 12f
    mov x11, #21
    b stress_fail
12:
    add x10, x10, #1
    cmp x22, x10
    b.eq 13f
    mov x11, #22
    b stress_fail
13:
    add x10, x10, #1
    cmp x23, x10
    b.eq 14f
    mov x11, #23
    b stress_fail
14:
    add x10, x10, #1
    cmp x24, x10
    b.eq 15f
    mov x11, #24
    b stress_fail
15:
    add x10, x10, #1
    cmp x25, x10
    b.eq 16f
    mov x11, #25
    b stress_fail
16:
    add x10, x10, #1
    cmp x26, x10
    b.eq 17f
    mov x11, #26
    b stress_fail
17:
    add x10, x10, #1
    cmp x27, x10
    b.eq 18f
    mov x11, #27
    b stress_fail
18:
    add x10, x10, #1
    cmp x28, x10
    b.eq 19f
    mov x11, #28
    b stress_fail
19:

    // Uptime must not go backwards across a switch.
    bl timer_uptime_ns
    ldr x9, [sp, #24]
    cmp x0, x9
    b.hs 20f
    mov x11, #1
    b stress_fail
20:

    ldr x9, [sp, #8]
    subs x9, x9, #1
    str x9, [sp, #8]
    b.ne stress_loop

    // Sleep 50 ms; the timer IRQ must wake us after at least 50 ms.
    bl timer_uptime_ns
    mov x19, x0
    mov x0, #50
    bl task_sleep
    bl timer_uptime_ns
    sub x20, x0, x19
    movz x9, #0xF080
    movk x9, #0x02FA, lsl #16        // 50,000,000 ns
    cmp x20, x9
    b.hs 21f
    mov x11, #2
    b stress_fail
21:
    movz x9, #0x6500
    movk x9, #0x1DCD, lsl #16        // 500,000,000 ns
    cmp x20, x9
    b.ls 22f
    mov x11, #3
    b stress_fail
22:

    adr x0, msg_sched_task_ok
    bl uart_puts
    ldr x0, [sp, #0]
    bl uart_puthex_min
    adr x0, msg_ok_end
    bl uart_puts
    b stress_finish

stress_fail:
    mov x21, x11                     // reason: 19-28 reg, 1 time, 2/3 sleep
    adrp x9, g_sched_fail
    add x9, x9, :lo12:g_sched_fail
    mov x10, #1
    str x10, [x9]
    adr x0, msg_sched_task_fail
    bl uart_puts
    ldr x0, [sp, #0]
    bl uart_puthex_min
    adr x0, msg_fail_reason
    bl uart_puts
    mov x0, x21
    bl uart_puthex_min
    adr x0, msg_crlf2
    bl uart_puts

stress_finish:
    adrp x9, g_sched_remaining
    add x9, x9, :lo12:g_sched_remaining
    ldr x10, [x9]
    sub x10, x10, #1
    str x10, [x9]
    cbnz x10, stress_exit

    bl task_dump
    adrp x9, g_sched_fail
    add x9, x9, :lo12:g_sched_fail
    ldr x10, [x9]
    cbz x10, 1f
    adr x0, msg_sched_fail
    b 2f
1:
    adr x0, msg_sched_pass
2:
    bl uart_puts

stress_exit:
    ldr x0, [sp, #0]
    mov x1, #0                       // exit code (#53)
    bl task_exit
3:
    bl task_yield
    b 3b

.section .rodata
msg_sched_task_ok:
    .asciz "SCHED-SELFTEST: task "
msg_ok_end:
    .asciz " regs ok time ok sleep ok\r\n"
msg_sched_task_fail:
    .asciz "SCHED-SELFTEST: FAIL task "
msg_fail_reason:
    .asciz " reason=0x"
msg_crlf2:
    .asciz "\r\n"
msg_sched_pass:
    .asciz "SCHED-SELFTEST: PASS\r\n"
msg_sched_fail:
    .asciz "SCHED-SELFTEST: FAIL\r\n"
#endif
