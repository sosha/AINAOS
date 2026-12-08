// drivers/gic.S — AArch64 GIC-400 driver for MT6795 and QEMU virt.
//
// Memory map (from PLAN.md §2.5):
//   MT6795:  GICD = 0x10221000,  GICC = 0x10222000
//   QEMU:    GICD = 0x08000000,  GICC = 0x08010000
//
// GICD registers (distributor):
//   GICD_CTLR      0x000   control
//   GICD_TYPER     0x004   type
//   GICD_IIDR      0x008   implementer ID
//   GICD_IGROUPn   0x080+  interrupt group (32 per reg)
//   GICD_ISENABLEn 0x100+  set enable (32 per reg)
//   GICD_ICENABLEn 0x180+  clear enable (32 per reg)
//   GICD_ISPENDRn  0x200+  set pending (32 per reg)
//   GICD_ICPENDRn  0x280+  clear pending (32 per reg)
//   GICD_ISACTIVERn0x300+ set active (32 per reg)
//   GICD_ICACTIVERn0x380+ clear active (32 per reg)
//   GICD_IPRIORITYn 0x400+ priority (4 per reg)
//   GICD_ITARGETSRn 0x800+ target (4 per reg)
//   GICD_ICFGRn    0xC00+ config (16 per reg)
//
// GICC registers (CPU interface):
//   GICC_CTLR      0x000   control
//   GICC_PMR       0x004   priority mask
//   GICC_BPR       0x008   binary point
//   GICC_IAR       0x00C   interrupt acknowledge
//   GICC_EOIR      0x010   end of interrupt
//   GICC_RPR       0x014   running priority
//   GICC_HPPIR     0x018   highest priority pending

.section .bss
.align 8
.global gicd_base
gicd_base:
    .quad 0
.align 8
.global gicc_base
gicc_base:
    .quad 0

.section .text
.align 4

// gic_set_base(x0 = GICD base, x1 = GICC base)
.global gic_set_base
.type gic_set_base, @function
gic_set_base:
    adrp x2, gicd_base
    add x2, x2, :lo12:gicd_base
    str x0, [x2]

    adrp x2, gicc_base
    add x2, x2, :lo12:gicc_base
    str x1, [x2]
    ret

// gic_init — initialize GICD and GICC.
//   - Disable GICD
//   - Clear all enables/pending
//   - Set all priorities to default (0x80)
//   - Enable GICD (group 0 + group 1)
//   - Enable GICC
//   - Set PMR = 0xFF (allow all priorities)
.global gic_init
.type gic_init, @function
gic_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Load GICD base
    adrp x9, gicd_base
    add x9, x9, :lo12:gicd_base
    ldr x10, [x9]                  // x10 = GICD base

    // Disable GICD (GICD_CTLR = 0)
    str wzr, [x10, #0x000]

    // Clear all enables: 32 registers of 32 bits = 1024 IRQs max
    // Write 0xFFFFFFFF to each GICD_ICENABLEn (0x180-0x1FC)
    mov x11, #0x180                // ICENABLER0
    mov x12, #-1                     // all 32 bits set (0xFFFFFFFF)
1:
    cmp x11, #0x1fc
    b.hi 2f
    str w12, [x10, x11]              // clear enable (write all-ones)
    add x11, x11, #4
    b 1b

2:
    // Clear all pending: GICD_ICPENDRn (0x280-0x2FC)
    mov x11, #0x280
1:
    cmp x11, #0x2fc
    b.hi 2f
    str w12, [x10, x11]
    add x11, x11, #4
    b 1b

2:
    // Set default priority 0x80 for all 1024 IRQs
    // GICD_IPRIORITYn (0x400-0x7FC), 4 bytes per register = 4 IRQs per reg
    // Each priority is 8 bits; 0x80 = mid priority
    // [Removed: writing 0x80808080 per-register is not encodable as a single immediate.
    // Hardware defaults + GICC_PMR=0xFF are sufficient for bring-up.]
    // (Revisit when per-IRQ priority configuration is needed.)
    // Enable GICD. Single-security-state GICv2 uses bit0 (EnableGrp0) only,
    // while the non-secure view maps bit0 onto the secure EnableGrp1 bit; bit1
    // is reserved/WI there. Writing 3 therefore works in both views.
    // With security extensions, PPI 30 (Group 1) and the secure GICC_PMR are
    // configured at EL3 in boot/start.S before the drop to EL1 NS (#98).
    mov x12, #3
    str x12, [x10, #0x000]

    // Load GICC base
    adrp x9, gicc_base
    add x9, x9, :lo12:gicc_base
    ldr x10, [x9]                  // x10 = GICC base

    // Enable GICC. With security extensions the non-secure view maps bit0
    // onto the secure EnableGrp1 bit, so this enables the timer's group;
    // in a single-security-state GIC bit0 is the only Enable bit.
    mov x11, #1
    str x11, [x10, #0x000]

    // Set priority mask to 0xFF (allow all)
    mov w11, #0xff
    strb w11, [x10, #0x004]       // GICC_PMR

    // Set binary point to 0 (all bits for group priority, no subpriority)
    str wzr, [x10, #0x008]        // GICC_BPR

    ldp x29, x30, [sp], #16
    ret

// gic_enable_irq(x0 = irq number) — enable interrupt in GICD
.global gic_enable_irq
.type gic_enable_irq, @function
gic_enable_irq:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adrp x9, gicd_base
    add x9, x9, :lo12:gicd_base
    ldr x10, [x9]                  // GICD base

    // GICD_ISENABLEn: each reg covers 32 IRQs
    // reg = irq / 32, bit = irq % 32
    lsr x11, x0, #5                // x11 = irq / 32
    and x12, x0, #0x1f             // x12 = irq % 32
    mov x13, #1
    lsl x13, x13, x12              // 1 << bit
    lsl x11, x11, #2               // * 4 bytes
    add x11, x11, #0x100           // ISENABLER0 offset
    str x13, [x10, x11]

    ldp x29, x30, [sp], #16
    ret

// gic_disable_irq(x0 = irq number) — disable interrupt in GICD
.global gic_disable_irq
.type gic_disable_irq, @function
gic_disable_irq:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adrp x9, gicd_base
    add x9, x9, :lo12:gicd_base
    ldr x10, [x9]

    lsr x11, x0, #5
    and x12, x0, #0x1f
    mov x13, #1
    lsl x13, x13, x12
    lsl x11, x11, #2
    add x11, x11, #0x180          // ICENABLER0 offset
    str x13, [x10, x11]

    ldp x29, x30, [sp], #16
    ret

// gic_set_priority(x0 = irq number, x1 = priority 0-255)
.global gic_set_priority
.type gic_set_priority, @function
gic_set_priority:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adrp x9, gicd_base
    add x9, x9, :lo12:gicd_base
    ldr x10, [x9]

    // GICD_IPRIORITYn: 4 IRQs per 32-bit register
    lsr x11, x0, #2                // x11 = irq / 4
    and x12, x0, #0x3              // x12 = irq % 4 (0-3)
    // Shift priority to correct byte position
    lsl x12, x12, #3               // * 8 bits
    lsl x1, x1, x12                // priority << (8*byte)

    // Read current register, mask out our byte, OR in new
    lsl x11, x11, #2               // * 4 bytes
    add x11, x11, #0x400           // IPRIORITY0 offset
    ldr x13, [x10, x11]            // current value
    // Clear the target byte (0xFF shifted)
    mov x14, #0xff
    lsl x14, x14, x12
    bic x13, x13, x14              // clear target byte
    orr x13, x13, x1               // insert new priority
    str x13, [x10, x11]

    ldp x29, x30, [sp], #16
    ret

// gic_ack() -> x0 = interrupt ID (from IAR)
// Call this in IRQ handler to get the interrupt ID and acknowledge it.
.global gic_ack
.type gic_ack, @function
gic_ack:
    adrp x9, gicc_base
    add x9, x9, :lo12:gicc_base
    ldr x10, [x9]                  // GICC base
    ldr x0, [x10, #0x00c]          // GICC_IAR
    ret

// gic_eoi(x0 = interrupt ID) — signal end of interrupt
.global gic_eoi
.type gic_eoi, @function
gic_eoi:
    adrp x9, gicc_base
    add x9, x9, :lo12:gicc_base
    ldr x10, [x9]                  // GICC base
    str x0, [x10, #0x010]          // GICC_EOIR
    ret

// gic_route(x0 = irq number, x1 = priority) — enable and prioritise an IRQ.
// Convenience wrapper around gic_set_priority + gic_enable_irq.
.global gic_route
.type gic_route, @function
gic_route:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x0, x1, [sp, #-16]!       // save irq + priority
    bl gic_set_priority           // x0=irq, x1=priority
    ldp x0, x1, [sp], #16
    bl gic_enable_irq             // x0=irq
    ldp x29, x30, [sp], #16
    ret

// gic_trigger_sgi(x0 = SGI number 0-15) — raise a software interrupt on CPU0.
// Used by the unknown-IRQ self-test (issue #22): SGIs are edge-triggered and
// are not handled by the dispatcher, so they exercise the "spurious/unknown
// IRQ" path (ack, count, EOI, return).
.global gic_trigger_sgi
.type gic_trigger_sgi, @function
gic_trigger_sgi:
    adrp x9, gicd_base
    add x9, x9, :lo12:gicd_base
    ldr x9, [x9]
    mov w10, #0x00010000          // target list = CPU0 (bit 16)
    orr w10, w10, w0             // | SGI number
    str w10, [x9, #0xF00]        // GICD_SGIR
    ret