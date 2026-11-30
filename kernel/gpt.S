// kernel/gpt.S — Minimal GUID Partition Table parsing stub.
//
// AINAOS stage-1 locates the cache partition (mmcblk0p17) inside the GPT
// before loading stage-2 from it.  The eMMC driver is currently a no-op
// stub, so gpt_find_partition() returns "not found" (-1) and stage-1
// falls back to its built-in payload.  Real GPT parsing goes here once
// drivers/mmc_mtk.S does actual MSDC0 PIO reads.

    .section .text
    .align 4
    .global gpt_find_partition
    .type gpt_find_partition, @function

// gpt_find_partition(name_in_x0)
//   x0   = pointer to ASCII partition name (e.g. "cache")
// Returns: x0 = sector offset of the partition, or -1 if not found.
gpt_find_partition:
    // No real eMMC GPT access yet.
    mov x0, #-1
    ret

    .size gpt_find_partition, . - gpt_find_partition
