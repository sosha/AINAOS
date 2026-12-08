// boot/stage1_loader.S — Stage-1 helpers for loading stage-2 from cache.
// Compiled into the main payload (boot).
//
// Tries to load stage-2 from the "cache" partition (mmcblk0p17) by
// querying GPT (kernel/gpt.S) and reading via eMMC PIO (drivers/mmc_mtk.S).
// If any step fails, returns -1 so boot falls back to built-in payload.
//
// Only built for MT6795 where GPT/eMMC drivers exist.

#ifdef PLATFORM_MT6795

    .section .text
    .align 4
    .global load_stage2_from_cache
    .type load_stage2_from_cache, @function

// load_stage2_from_cache — try to load stage-2 from cache partition.
// Returns 0 on success (magic + CRC valid), -1 on failure.
load_stage2_from_cache:
    // x0 = pointer to "cache" string
    adr x0, cache_name
    bl gpt_find_partition
    cmp x0, #-1
    b.eq 1f              // GPT lookup failed -> fallback

    // x0 = cache partition sector offset (not used yet)
    // TODO: read stage2.bin from eMMC via mmc_read_block(x0)
    //       verify magic "AINA", version, crc32
    //       copy payload to RAM, jump to entry point
    // For now just return failure so boot continues with built-in payload.
1:
    mov x0, #-1
    ret

.section .rodata
cache_name:
    .asciz "cache"

#endif