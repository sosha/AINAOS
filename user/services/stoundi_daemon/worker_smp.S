// user/services/stoundi_daemon/worker_smp.S — Row-split partitioning for parallel
// Cortex-A53 matvec execution in Stoundi (Milestone 5 SMP acceleration).
// Pure math: produces exact, disjoint [start_row, end_row) ranges across N workers,
// handling non-divisible row counts with zero dropped or duplicated rows.

.include "include/asm_macros.inc"
.include "include/errno.inc"

.section .text

// stoundi_smp_partition_rows(w0 = total_rows, w1 = n_workers, w2 = worker_id,
//                            x3 = out_start_u32, x4 = out_end_u32) -> w0 = E_OK / EINVAL
FUNC_BEGIN stoundi_smp_partition_rows
    cbz w1, 9f
    cmp w2, w1
    b.hs 9f

    udiv w5, w0, w1                  // base = total / n_workers
    msub w6, w5, w1, w0              // rem  = total % n_workers

    // start = worker_id * base + min(worker_id, rem)
    mul  w7, w2, w5
    cmp  w2, w6
    csel w8, w2, w6, lo
    add  w7, w7, w8

    // count = base + (worker_id < rem ? 1 : 0)
    cmp  w2, w6
    cinc w9, w5, lo
    add  w10, w7, w9                 // end = start + count

    cbz x3, 1f
    str w7,  [x3]
1:  cbz x4, 2f
    str w10, [x4]
2:  mov w0, #E_OK
    ret
9:
    mov w0, #EINVAL
    ret
FUNC_END stoundi_smp_partition_rows
