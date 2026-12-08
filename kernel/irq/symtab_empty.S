// kernel/irq/symtab_empty.S — empty, weak symbol table.
//
// kernel/irq/symbols.S always references __symtab_start/__symtab_end. The
// build's first link pass (no table yet) and any build without the generated
// table use these weak definitions; the strong ones from
// build/symtab.<platform>.S override them in the final link.
//
// Issue #21 [P2-02].

.section .rodata
.balign 32
.weak __symtab_start
.weak __symtab_end
__symtab_start:
__symtab_end:
.balign 32
