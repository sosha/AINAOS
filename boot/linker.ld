/* AINAOS linker script for the MT6795 payload.
 *
 * LK loads the kernel to 0x40080000. The ELF must be a single load region
 * with no segment at address 0, otherwise QEMU's DTB and some loaders
 * misbehave. See docs/toolchain.md.
 */

ENTRY(_start)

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
        *(.fontdata)
    }

    .data : {
        *(.data*)
    }

    .bss (NOLOAD) : {
        __bss_start = .;
        *(.bss*)
        *(COMMON)
        *(.ttfscratch)
        __bss_end = .;
    }

    __aina_end = .;

    /DISCARD/ : {
        *(.note*)
        *(.comment)
        *(.ARM.attributes)
        *(.eh_frame*)
    }
}
