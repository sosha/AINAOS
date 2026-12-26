// hal/mmc_stub_qemu.S — QEMU-only stand-in for the MSDC0 eMMC driver.
//
// QEMU virt has no eMMC, so hal/mmc_hal.S is excluded from QEMU builds.
// This stub lets kernel/gpt.S run under QEMU against a GPT disk image
// loaded into RAM with QEMU's `-device loader,file=...,addr=...` option
// (the same trick tests/unit/test_storage.sh uses for Stage-2 blobs).
//
// The shell sets g_mmc_stub_base to the image address, e.g.:
//   gpt 0x46000000
//   part find boot 0x46000000
// mmc_read_block(lba, dst, count) then copies count*512 bytes from
// g_mmc_stub_base + lba*512. Base 0 (unset) reads as 0 blocks, which the
// GPT parser reports as a read failure instead of faulting on address 0.
//
// This file is empty in MT6795 builds (guarded by UART_QEMU, which the
// Makefile only defines for PLATFORM=qemu).

#ifdef UART_QEMU

    .section .bss
    .align 8
    .global g_mmc_stub_base
g_mmc_stub_base:
    .zero 8

// mmc_init diagnostic globals (defined by hal/mmc_hal.S on MT6795):
// start.S's stage-2 boot diagnostics (#105) reference them on every
// platform, so the stub provides zeroed stand-ins. Excluded under
// MMC_SELFTEST, whose link uses the real hal definitions.
#ifndef MMC_SELFTEST
    .global g_mmc_init_stage
g_mmc_init_stage:
    .zero 8
    .global g_mmc_last_error
g_mmc_last_error:
    .zero 8
    .global g_mmc_diag_hclk
g_mmc_diag_hclk:
    .zero 8
    .global g_mmc_diag_aux
g_mmc_diag_aux:
    .zero 8
    .global g_mmc_diag_cfg
g_mmc_diag_cfg:
    .zero 8
    .global g_mmc_diag_sts
g_mmc_diag_sts:
    .zero 8
#endif

// The stub functions are excluded from MMC_SELFTEST builds: the
// fault-injection image links the real hal/mmc_hal.S (fake MMIO)
// instead. The BSS symbol above stays defined because kernel/shell/
// shell.S references it in every non-MT6795 build.
#ifndef MMC_SELFTEST

    .section .text
    .align 4

// mmc_init() -> x0 = 0 (the RAM image is always "ready")
    .global mmc_init
    .type mmc_init, @function
mmc_init:
    mov x0, #0
    ret
.size mmc_init, . - mmc_init

// RAM-backed image writes are synchronous, so the durability barrier is a no-op.
.global mmc_flush
.type mmc_flush, @function
mmc_flush:
    mov x0, #0
    ret
.size mmc_flush, . - mmc_flush

// mmc_read_block(lba=x0, dst=x1, count=x2) -> x0 = blocks copied (0 if no
// image base is set). Preserves x19-x26 per the AAPCS.
    .global mmc_read_block
    .type mmc_read_block, @function
mmc_read_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                      // lba
    mov x20, x1                      // dst
    mov x21, x2                      // count

    adrp x22, g_mmc_stub_base
    add x22, x22, :lo12:g_mmc_stub_base
    ldr x22, [x22]                   // image base
    cbz x22, stub_ret0

    lsl x23, x19, #9                 // lba * 512
    add x22, x22, x23                // src = base + lba*512
    lsl x23, x21, #5                 // chunks = count * 512 / 16
    cbz x23, stub_done
1:
    ldp x24, x25, [x22], #16
    stp x24, x25, [x20], #16
    subs x23, x23, #1
    b.ne 1b

stub_done:
    mov x0, x21                      // blocks copied
    b stub_exit
stub_ret0:
    mov x0, #0
stub_exit:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_read_block, . - mmc_read_block

// mmc_write_block(lba=x0, src=x1, count=x2) -> x0 = blocks copied (0 if no
// image base is set). Mirror of the read path above; the expdb ring
// (#108) writes through this on QEMU. Preserves x19-x26 per the AAPCS.
    .global mmc_write_block
    .type mmc_write_block, @function
mmc_write_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                      // lba
    mov x20, x1                      // src
    mov x21, x2                      // count

    adrp x22, g_mmc_stub_base
    add x22, x22, :lo12:g_mmc_stub_base
    ldr x22, [x22]                   // image base
    cbz x22, wstub_ret0

    lsl x23, x19, #9                 // lba * 512
    add x22, x22, x23                // dst = base + lba*512
    lsl x23, x21, #5                 // chunks = count * 512 / 16
    cbz x23, wstub_done
1:
    ldp x24, x25, [x20], #16
    stp x24, x25, [x22], #16
    subs x23, x23, #1
    b.ne 1b

wstub_done:
    mov x0, x21                      // blocks copied
    b wstub_exit
wstub_ret0:
    mov x0, #0
wstub_exit:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size mmc_write_block, . - mmc_write_block

// MSDC0 IRQ stub: QEMU virt has no eMMC, so INTID 111 never fires. The
// dispatcher still references the symbol, so provide an empty handler
// (the real one is in hal/mmc_hal.S, excluded from QEMU builds).
    .global mmc_irq_handler
    .type mmc_irq_handler, @function
mmc_irq_handler:
    ret
.size mmc_irq_handler, . - mmc_irq_handler

#endif // !MMC_SELFTEST
#endif // UART_QEMU
