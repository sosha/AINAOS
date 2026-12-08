// kernel/irq/symbols.S — address-to-symbol lookup for fault dumps.
//
// Issue #21 [P2-02]. The table is generated at build time from the linked
// ELF (tools/gen_symtab.py) and contains only text symbols, sorted by
// address, in 32-byte entries:
//
//   .quad address
//   .asciz "name"        (up to 23 characters)
//   .balign 32
//
// __symtab_start == __symtab_end when no table was linked; symbolize then
// falls back to printing the raw address.

.equ SYM_ENTRY_SIZE, 32
.equ SYM_NAME_OFF,   8

.section .text
.global symbolize
.type symbolize, @function

// symbolize(x0 = address) — prints "name+0x<offset>" or "0x<address>".
symbolize:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0                    // target address
    adrp x20, __symtab_start
    add x20, x20, :lo12:__symtab_start
    adrp x21, __symtab_end
    add x21, x21, :lo12:__symtab_end
    mov x22, #0                    // best address so far
    mov x23, #0                    // best entry so far

sym_loop:
    cmp x20, x21
    b.hs sym_done
    ldr x9, [x20]
    cmp x9, x19
    b.hi sym_next                  // entry starts after the target
    cmp x9, x22
    b.ls sym_next                  // not better than the current best
    mov x22, x9
    mov x23, x20
sym_next:
    add x20, x20, #SYM_ENTRY_SIZE
    b sym_loop

sym_done:
    cbz x23, sym_unknown
    add x0, x23, #SYM_NAME_OFF
    bl uart_puts
    adr x0, msg_plus
    bl uart_puts
    sub x0, x19, x22
    bl uart_puthex_min
    b sym_out

sym_unknown:
    mov x0, x19
    bl uart_puthex

sym_out:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_plus:
    .asciz "+0x"
