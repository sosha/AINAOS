/* AINAOS linker script for the MT6795 payload.
 *
 * LK loads the kernel to 0x40080000. The ELF must be a single load region
 * with no segment at address 0, otherwise QEMU's DTB and some loaders
 * misbehave. See docs/toolchain.md.
 */

ENTRY(_start)

/* .fontdata (Segoe atlases) sits after .bss so its ~2.4 MB cannot push
 * .rodata/.bss out of ADR (+-1 MB) range of boot code. It must carry the
 * alloc flag (.section .fontdata,"a" in fb_segoe_hal.S) or ld leaves it
 * outside every PT_LOAD and QEMU's -kernel loader never loads it. */
SECTIONS
{
    . = 0x40080000;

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
     * reached via ADRP only. */
    .ttfscratch (NOLOAD) : {
        *(.ttfscratch)
    }

    /* Segoe glyph atlases (fb_segoe_hal.S): placed last so their ~2.4 MB
     * does not push .rodata/.bss out of ADR (+-1 MB) range of boot code.
     * Reached via ADRP only. LMA is packed right after .data (== __bss_start,
     * which is NOLOAD so the file has no hole): boot/start.S copies the
     * atlases from LMA to VMA before zeroing .bss, so LK does not inflate
     * megabytes of zero padding on every boot. */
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
