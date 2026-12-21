/* AINAOS stage-2full linker script (#105 task 2).
 *
 * Same layout as boot/linker.ld, but the payload is linked at the
 * stage-2 load address (S2_LOAD_ADDR in boot/stage1_loader.S) instead
 * of the LK load address, so the stage-1 loader can copy the flat
 * image there and jump straight to it: all absolute references
 * (__vectors_start2, __bss_start, ...) resolve to the load address.
 * ENTRY stays _start (the full kernel entry in boot/start.S).
 *
 * Layout must stay in sync with boot/linker.ld and boot/stage2.ld
 * (only the base address / ENTRY differ) — change all three together.
 */

ENTRY(_start)

SECTIONS
{
    . = 0x46200000;

    .text.boot : {
        KEEP(*(.text.boot))
    }
    .text : {
        *(.text*)
        . = ALIGN(0x1000);
        __llm_blob_start = .;
        KEEP(*(.llm.entry))
        KEEP(*(.llm.code))
        KEEP(*(.llm.weights))
        __llm_blob_end = .;
        . = ALIGN(8);
        __memsvc_blob_start = .;
        KEEP(*(.memsvc.entry))
        KEEP(*(.memsvc.code))
        __memsvc_blob_end = .;
    }

    . = ALIGN(0x800);
    .vectors : {
        __vectors_start = .;
        KEEP(*(.vectors))
    }

    . = ALIGN(0x800);
    .vectors2 : {
        __vectors_start2 = .;
        KEEP(*(.vectors2))
    }

    .rodata : {
        *(.rodata*)
    }

    .data : {
        *(.data*)
    }

    .bss (NOLOAD) : {
        __bss_start = .;
        *(.bss*)
        *(COMMON)
        __bss_end = .;
    }

    /* TTF rasterizer scratch arenas (fb_ttf.S): ~1.2 MB of buffers that
     * are fully overwritten before use, so no zero-init (NOLOAD). Placed
     * after .bss for the same ADR-range reason as .fontdata below;
     * reached via ADRP only. (Mirror of boot/linker.ld.) */
    .ttfscratch (NOLOAD) : {
        *(.ttfscratch)
    }

    /* AT-packed after .data exactly like boot/linker.ld: without the
       LMA packing the flat binary carries a multi-MB zero hole for
       .bss and the stage-1 loader's payload cap rejects it (#145). */
    .fontdata : AT(__bss_start) {
        __fontdata_start = .;
        *(.fontdata)
        __fontdata_end = .;
    }

    __aina_end = .;

    /DISCARD/ : {
        *(.note*)
        *(.comment)
        *(.ARM.attributes)
        *(.eh_frame*)
    }
}
