/* Linker script for AINA flat user binaries (issue #52).
 *
 * A flat binary is linked at its final user virtual address (the fixed user
 * window from #51), so absolute addresses and adrp/adr resolve without
 * relocation at load time. The region is one contiguous file image:
 *
 *   __image_start  .text          code
 *                  .rodata        read-only data
 *   __data_start   .data          initialised writable data
 *   __bss_start    .bss (NOLOAD)  zeroed by the loader
 *   __bss_end
 *
 * tools/mkainabin.py turns [__image_start, __bss_start) into the file payload
 * (text_size = __data_start - __image_start, data_size = __bss_start -
 * __data_start) and the loader copies it to the process slab.
 */

OUTPUT_FORMAT("elf64-littleaarch64")
OUTPUT_ARCH(aarch64)
ENTRY(_start)

SECTIONS
{
    . = 0x0000004000000000;

    __image_start = .;
    .text : {
        *(.text*)
    }

    . = ALIGN(16);
    .rodata : {
        *(.rodata*)
    }

    . = ALIGN(16);
    __data_start = .;
    .data : {
        *(.data*)
    }

    . = ALIGN(16);
    __bss_start = .;
    .bss : {
        *(.bss*)
        *(COMMON)
    }
    . = ALIGN(16);
    __bss_end = .;

    /DISCARD/ : {
        *(.note*)
        *(.comment)
        *(.ARM.attributes)
        *(.eh_frame*)
    }
}
