// user/memsvc.S — Resident memory & indexing service (#142).
//
// A detached EL0 service (like the LLM daemon, user/llm_daemon.S):
// the blob in .memsvc.entry runs as its own EL0 task, supervised by
// kernel/aisvc.S. Hosts (shell/GUI/LLM harness) never touch the table
// directly — they use the kernel helpers below over the shared SHM
// mailbox (PA 0x58800000, window VA +8 MB):
//   memsvc_store(key, val) / memsvc_query(key) -> value ptr or -1
//
// The entry table lives INSIDE the shared SHM window (mailbox+0x1000),
// so it survives a daemon crash/respawn: launch deliberately does not
// clear the table magic. Reboot persistence: on builds with AINA-FS
// (MT6795 / FSRAM_SELFTEST / AFS_SELFTEST) every successful store is
// written through to /memsvc.bin (raw table image) by the EL1 helper
// after the ack, and loaded back once by memsvc_ensure on first use
// after boot. Non-mounted/no-AFS builds stay SHM-only (best-effort:
// persistence failures never fail the store).
//
// Crash test: storing key "CRASH" faults the EL0 task deliberately
// (same sentinel pattern as the LLM daemon, #69); the supervisor
// respawns the service and the table is still intact.

.equ SYS_EXIT,       0
.equ SYS_IPC_RECV,   13
.equ SYS_SHM_MAP,    14
.equ SYS_AI_START,   36

// Mailbox offsets (within the service window at PA 0x58800000).
// Region-1 layout: daemon mailbox/state header +0x0, LLM ext-weights
// window +1MB..+8MB (7 MB cap, llm_load_path), this mailbox at +8MB.
// (Was +4MB: inside the weights span for >3MB blobs — memsvc init
// zeroed layer-6 weights of the large preset, #147.)
.equ MB_MAGIC,   0x00                 // "AINM" once table initialised
.equ MB_CMD,     0x04                 // 1=store, 2=query
.equ MB_REQ,     0x08
.equ MB_ACK,     0x0C
.equ MB_STATUS,  0x10                 // 0 ok, 1 not-found, 2 table full
.equ MB_KEY,     0x20                 // char[32]
.equ MB_VAL,     0x40                 // char[96]
.equ MB_TABLE,   0x1000
.equ ENT_VALID,  0
.equ ENT_KEY,    8
.equ ENT_VAL,    40
.equ ENT_SIZE,   144
.equ ENT_COUNT,  512
.equ MEM_TBL_BYTES, 73728               // ENT_COUNT * ENT_SIZE (raw table image)
.equ MB_PA,      0x58800000

.equ TCB_STATE,  140
.equ TCB_SIZE,   688
.equ ST_UNUSED,  0
.equ ST_EXITED,  4

// =========================================================================
// EL0 Resident Service Image (.memsvc.entry — linked at offset 0 of
// __memsvc_blob_start, copied into the task's user window at launch)
// =========================================================================
.section .memsvc.entry, "ax"
.align 4

.global memsvc_entry
.type memsvc_entry, @function
memsvc_entry:
    // Map the shared SHM window (region 1, 10 MB at 0x4030000000;
    // mailbox sits at +8 MB, past the ext-weights span).
    mov x0, #1
    movz x1, #0x00A0, lsl #16
    mov x8, #SYS_SHM_MAP
    svc #0
    cmp x0, #0
    b.lt memsvc_exit
    mov x20, x0
    add x20, x20, #0x800000          // mailbox VA (PA 0x58800000)
    // Initialise the table iff the magic is absent (first boot);
    // a respawn after a crash finds the magic and keeps the table.
    ldr w9, [x20, #MB_MAGIC]
    movz w10, #0x4941
    movk w10, #0x4D4E, lsl #16       // "AINM" (LE)
    cmp w9, w10
    b.eq memsvc_loop
    add x9, x20, #MB_TABLE
    movz x10, #ENT_COUNT
    movz x11, #ENT_SIZE
    mul x10, x10, x11
1:
    cbz x10, 2f
    str xzr, [x9], #8
    sub x10, x10, #8
    b 1b
2:
    movz w10, #0x4941
    movk w10, #0x4D4E, lsl #16
    str w10, [x20, #MB_MAGIC]
    dsb ish

memsvc_loop:
    sub sp, sp, #80
    add x0, sp, #0                   // &src_pid
    add x1, sp, #16                  // msg_buf[64]
    mov x2, #63
    mov x3, #0                       // blocking
    mov x8, #SYS_IPC_RECV
    svc #0
    cmp x0, #0
    b.ge 1f
    add sp, sp, #80
    b memsvc_loop
1:
    add sp, sp, #80

    // Crash-test sentinel: key "CRASH" -> deliberate EL0 fault (#142).
    // Same pattern as the LLM daemon (#69): probe a kernel VA so the
    // EL0 fault path kills this task (and only this task).
    ldr w9, [x20, #MB_KEY]
    movz w10, #0x5243
    movk w10, #0x5341, lsl #16       // "CRAS"
    cmp w9, w10
    b.ne ms_ai_probe
    ldrb w10, [x20, #MB_KEY + 4]
    cmp w10, #'H'
    b.ne ms_ai_probe
    movz x9, #0x4008, lsl #16
    ldr w0, [x9]

    // Authorization probe (#142): key "AISTART" -> attempt SYS_AI_START
    // from this EL0 service task (pid != 1) and store the verdict as the
    // value ("DENIED" for -EPERM, "ALLOWED" if a pid was returned). The
    // shell test then queries the key to confirm non-PID1 EL0 tasks
    // cannot spawn supervised services.
ms_ai_probe:
    ldr w9, [x20, #MB_KEY]
    movz w10, #0x4941
    movk w10, #0x5453, lsl #16       // "AIST" (LE bytes A,I,S,T)
    cmp w9, w10
    b.ne memsvc_proc
    ldrb w10, [x20, #MB_KEY + 4]
    cmp w10, #'A'
    b.ne memsvc_proc
    ldrb w10, [x20, #MB_KEY + 5]
    cmp w10, #'R'
    b.ne memsvc_proc
    ldrb w10, [x20, #MB_KEY + 6]
    cmp w10, #'T'
    b.ne memsvc_proc
    mov x8, #SYS_AI_START
    svc #0                           // x0 = pid (>0) or -EPERM
    add x9, x20, #MB_VAL
    cmp x0, #0
    b.le ms_ai_denied
    movz w10, #0x4C41
    movk w10, #0x4F4C, lsl #16       // "ALLO"
    str w10, [x9]
    movz w10, #0x4557
    movk w10, #0x0044, lsl #16       // "WED\0"
    str w10, [x9, #4]
    b memsvc_proc                    // dispatch store (cmd=1) as usual
ms_ai_denied:
    movz w10, #0x4544
    movk w10, #0x494E, lsl #16       // "DENI"
    str w10, [x9]
    movz w10, #0x4445                // "ED\0\0"
    str w10, [x9, #4]
    b memsvc_proc                    // dispatch store (cmd=1) as usual

memsvc_proc:
    ldr w9, [x20, #MB_CMD]
    cmp w9, #1
    b.eq memsvc_el0_store
    cmp w9, #2
    b.eq memsvc_el0_query
    b memsvc_ack

memsvc_el0_store:
    add x21, x20, #MB_TABLE
    mov x22, #ENT_COUNT
ms_find:
    cbz x22, ms_nospace
    ldr w9, [x21, #ENT_VALID]
    cbz w9, ms_use
    add x9, x21, #ENT_KEY
    add x10, x20, #MB_KEY
    mov x11, #32
ms_cmp:
    cbz x11, ms_use                  // 32 equal bytes: overwrite slot
    ldrb w12, [x9], #1
    ldrb w13, [x10], #1
    cmp w12, w13
    b.ne ms_next
    cbz w12, ms_use                  // both NUL: keys equal (strcmp)
    sub x11, x11, #1
    b ms_cmp
ms_next:
    add x21, x21, #ENT_SIZE
    sub x22, x22, #1
    b ms_find
ms_use:
    mov w9, #1
    str w9, [x21, #ENT_VALID]
    add x9, x21, #ENT_KEY
    add x10, x20, #MB_KEY
    mov x11, #32
ms_ck:
    cbz x11, ms_cv
    ldrb w12, [x10], #1
    strb w12, [x9], #1
    sub x11, x11, #1
    b ms_ck
ms_cv:
    add x9, x21, #ENT_VAL
    add x10, x20, #MB_VAL
    mov x11, #96
ms_cvv:
    cbz x11, ms_stored
    ldrb w12, [x10], #1
    strb w12, [x9], #1
    sub x11, x11, #1
    b ms_cvv
ms_stored:
    str wzr, [x20, #MB_STATUS]
    b memsvc_ack
ms_nospace:
    mov w9, #2
    str w9, [x20, #MB_STATUS]
    b memsvc_ack

memsvc_el0_query:
    add x21, x20, #MB_TABLE
    mov x22, #ENT_COUNT
mq_find:
    cbz x22, mq_miss
    ldr w9, [x21, #ENT_VALID]
    cbz w9, mq_next
    add x9, x21, #ENT_KEY
    add x10, x20, #MB_KEY
    mov x11, #32
mq_cmp:
    cbz x11, mq_hit
    ldrb w12, [x9], #1
    ldrb w13, [x10], #1
    cmp w12, w13
    b.ne mq_next
    cbz w12, mq_hit                  // both NUL: keys equal (strcmp)
    sub x11, x11, #1
    b mq_cmp
mq_next:
    add x21, x21, #ENT_SIZE
    sub x22, x22, #1
    b mq_find
mq_hit:
    add x9, x21, #ENT_VAL
    add x10, x20, #MB_VAL
    mov x11, #96
mq_cv:
    cbz x11, mq_ok
    ldrb w12, [x9], #1
    strb w12, [x10], #1
    sub x11, x11, #1
    b mq_cv
mq_ok:
    str wzr, [x20, #MB_STATUS]
    b memsvc_ack
mq_miss:
    strb wzr, [x20, #MB_VAL]
    mov w9, #1
    str w9, [x20, #MB_STATUS]

memsvc_ack:
    ldr w9, [x20, #MB_REQ]
    str w9, [x20, #MB_ACK]
    dsb ish
    b memsvc_loop

memsvc_exit:
    mov x8, #SYS_EXIT
    svc #0
1:
    b 1b

.section .bss
.balign 8
g_memsvc_pid:       .skip 8
g_memsvc_announced: .skip 8
.global g_memsvc_persist_loaded
g_memsvc_persist_loaded: .skip 8        // 1 once the AFS load ran (or ENOENT)

.section .text
.align 4

// memsvc_mb_pa() -> x0 = mailbox PA (0x58800000). Leaf.
.type memsvc_mb_pa, @function
memsvc_mb_pa:
    movz x0, #0x5880, lsl #16        // 0x58800000
    ret

// memsvc_table_pa() -> x0 = table PA (mailbox + MB_TABLE). Leaf.
.type memsvc_table_pa, @function
memsvc_table_pa:
    movz x0, #0x5880, lsl #16        // MB_PA
    add x0, x0, #MB_TABLE
    ret

// memsvc_launch() -> x0 = pid (1..7) or -1. Idempotent ensure:
// returns the live pid, relaunches if the slot is UNUSED/EXITED.
// NOTE: unlike llm_launch_daemon this does NOT clear the mailbox --
// the table must survive a crash/respawn cycle (#142).
.global memsvc_launch
.type memsvc_launch, @function
memsvc_launch:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adrp x9, g_memsvc_pid
    add x9, x9, :lo12:g_memsvc_pid
    ldr x19, [x9]
    cbz x19, memsvc_do_launch

    adrp x10, g_tcb_array
    add x10, x10, :lo12:g_tcb_array
    mov x11, #TCB_SIZE
    mul x11, x19, x11
    add x10, x10, x11
    ldr w12, [x10, #TCB_STATE]
    cmp w12, #ST_UNUSED
    b.eq memsvc_do_launch
    cmp w12, #ST_EXITED
    b.eq memsvc_do_launch
    mov x0, x19
    b memsvc_launch_ret

memsvc_do_launch:
    adrp x9, g_memsvc_announced
    add x9, x9, :lo12:g_memsvc_announced
    str wzr, [x9]

    movz x0, #0x40, lsl #32          // USER_VA_BASE
    mov x1, #0                       // auto stack
    movz x2, #0x40, lsl #32
    movk x2, #0x1F, lsl #16          // user SP
    bl task_create_user
    cmn x0, #1
    b.eq memsvc_launch_fail
    mov x19, x0

    adrp x9, g_memsvc_pid
    add x9, x9, :lo12:g_memsvc_pid
    str x19, [x9]

    movz x9, #0x5000, lsl #16
    lsl x10, x19, #21
    add x9, x9, x10
    adrp x10, __memsvc_blob_start
    add x10, x10, :lo12:__memsvc_blob_start
    adrp x11, __memsvc_blob_end
    add x11, x11, :lo12:__memsvc_blob_end
1:
    cmp x10, x11
    b.hs 2f
    ldr x12, [x10], #8
    str x12, [x9], #8
    b 1b
2:
    dsb ish
    ic iallu
    dsb ish
    isb
    mov x0, x19
    b memsvc_launch_ret

memsvc_launch_fail:
    mov x0, #-1
memsvc_launch_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ---------------------------------------------------------------------
// AINA-FS persistence (#142): write-through /memsvc.bin (raw table).
// Active only on builds that link ainafs.S; every failure is ignored
// (the SHM table remains authoritative for the running session).
// Both routines preserve x19-x24 for their EL1 callers.
// ---------------------------------------------------------------------
.type memsvc_persist_save, @function
memsvc_persist_save:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
#if defined(PLATFORM_MT6795) || defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
    adrp x9, g_fs_mounted                  // FS mounted?
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbz x9, ms_save_done
    adrp x19, g_fs_root_inode              // root dir inode
    add x19, x19, :lo12:g_fs_root_inode
    ldr x19, [x19]
    mov x0, x19
    adr x1, msg_memsvc_bin
    mov x2, #10                            // "memsvc.bin"
    bl afs_lookup
    cmp x0, #0
    b.ge ms_save_have
    mov x0, x19                            // create(root, name, len, mode)
    adr x1, msg_memsvc_bin
    mov x2, #10
    movz x3, #0x81a4                       // IFREG | 0644
    bl afs_create
    cmp x0, #0
    b.lt ms_save_done
ms_save_have:
    mov x20, x0                            // inode
    bl memsvc_table_pa
    mov x2, x0                             // buffer = table PA
    mov x0, x20
    mov x1, xzr                            // offset 0
    movz x3, #1, lsl #16
    add x3, x3, #0x2000                // MEM_TBL_BYTES (73728)
    bl afs_write_file                      // result ignored (best-effort)
#endif
ms_save_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.type memsvc_persist_load, @function
memsvc_persist_load:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
#if defined(PLATFORM_MT6795) || defined(FSRAM_SELFTEST) || defined(AFS_SELFTEST)
    adrp x9, g_memsvc_persist_loaded       // already loaded this boot?
    add x9, x9, :lo12:g_memsvc_persist_loaded
    ldr x9, [x9]
    cbnz x9, ms_load_done
    adrp x9, g_fs_mounted                  // mounted yet? if not, retry
    add x9, x9, :lo12:g_fs_mounted         // on a later ensure (flag
    ldr x9, [x9]                           // stays clear)
    cbz x9, ms_load_done
    adrp x9, g_memsvc_persist_loaded       // mark attempted (load or
    add x9, x9, :lo12:g_memsvc_persist_loaded
    mov x10, #1
    str x10, [x9]
    adrp x19, g_fs_root_inode
    add x19, x19, :lo12:g_fs_root_inode
    ldr x19, [x19]
    mov x0, x19
    adr x1, msg_memsvc_bin
    mov x2, #10
    bl afs_lookup
    cmp x0, #0
    b.lt ms_load_done                      // no save file: fresh table
    mov x20, x0                            // inode
    bl memsvc_table_pa
    mov x2, x0                             // buffer = table PA
    mov x0, x20
    mov x1, xzr
    movz x3, #1, lsl #16
    add x3, x3, #0x2000                // MEM_TBL_BYTES (73728)
    bl afs_read_file
    cmp x0, #0
    b.lt ms_load_done                      // read error: keep table
    cmp x0, #MEM_TBL_BYTES
    b.eq ms_load_done
    mov x21, x0                            // short read: zero the tail
    bl memsvc_table_pa                     // (partial/garbled file)
    mov x9, x0
    add x10, x9, #MEM_TBL_BYTES
    add x9, x9, x21
ms_load_zero:
    cmp x9, x10
    b.hs ms_load_done
    strb wzr, [x9], #1
    b ms_load_zero
#endif
ms_load_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// memsvc_ensure() -> x0 = pid or -1. Launch + wait for the mailbox
// magic (published by the EL0 entry on first boot; preserved across
// respawns, so this also succeeds instantly after a crash relaunch).
.global memsvc_ensure
.type memsvc_ensure, @function
memsvc_ensure:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    bl memsvc_launch
    cmn x0, #1
    b.eq memsvc_ensure_fail
    mov x19, x0
    bl memsvc_mb_pa
    mov x20, x0
    mov w21, #20000
    movz w10, #0x4941
    movk w10, #0x4D4E, lsl #16       // "AINM"
1:
    ldr w11, [x20, #MB_MAGIC]
    cmp w11, w10
    b.eq memsvc_ensure_ok
    stp x10, x20, [sp, #-16]!
    bl task_yield
    ldp x10, x20, [sp], #16
    subs w21, w21, #1
    b.ne 1b
    b memsvc_ensure_fail
memsvc_ensure_ok:
    bl memsvc_persist_load             // once per boot (#142); no-op
    mov x0, x19                        // when AFS is absent/unmounted
    b memsvc_ensure_ret
memsvc_ensure_fail:
    mov x0, #-1
memsvc_ensure_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// memsvc_pid() -> x0 = current service pid or -1.
.global memsvc_pid
.type memsvc_pid, @function
memsvc_pid:
    adrp x0, g_memsvc_pid
    add x0, x0, :lo12:g_memsvc_pid
    ldr x0, [x0]
    cbz x0, 1f
    ret
1:
    mov x0, #-1
    ret

// memsvc_xfer(x0 = key, x1 = val_or_null, w2 = cmd) -> x0 = status
// (0 ok, 1 not-found, 2 full, -1 transport). Internal shared path:
// copies key/val into the mailbox, posts the IPC wakeup, and waits
// for the ack (or daemon exit) with yields.
.type memsvc_xfer, @function
memsvc_xfer:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                      // key
    mov x20, x1                      // val (may be NULL)
    mov w24, w2                      // cmd (w21 is clobbered by ensure!)
    bl memsvc_ensure
    cmn x0, #1
    b.eq memsvc_xfer_fail
    mov x22, x0                      // pid
    bl memsvc_mb_pa
    mov x23, x0                      // mailbox PA
    // Zero key/val fields first: stale bytes beyond the NUL must not
    // leak into EL0 compares/copies from earlier transfers.
    add x9, x23, #MB_KEY
    mov x10, #4
    mov x11, xzr
1:
    cbz x10, 11f
    str x11, [x9], #8
    sub x10, x10, #1
    b 1b
11:
    add x9, x23, #MB_VAL
    mov x10, #12
1:
    cbz x10, 11f
    str x11, [x9], #8
    sub x10, x10, #1
    b 1b
11:
    // copy key (<=31 chars + NUL)
    add x9, x23, #MB_KEY
    mov x10, #0
1:
    cmp x10, #31
    b.hs 2f
    ldrb w11, [x19, x10]
    strb w11, [x9, x10]
    cbz w11, 3f
    add x10, x10, #1
    b 1b
2:
    strb wzr, [x9, x10]
3:
    // copy val when storing
    cbz x20, 4f
    add x9, x23, #MB_VAL
    mov x10, #0
5:
    cmp x10, #95
    b.hs 6f
    ldrb w11, [x20, x10]
    strb w11, [x9, x10]
    cbz w11, 7f
    add x10, x10, #1
    b 5b
6:
    strb wzr, [x9, x10]
7:
4:
    str w24, [x23, #MB_CMD]
    ldr w24, [x23, #MB_REQ]
    add w24, w24, #1
    str w24, [x23, #MB_REQ]
    dsb ish
    mov x0, x22
    mov x1, #0
    adr x2, msg_memsvc_wake
    mov x3, #1
    bl ipc_post_msg
    mov w9, #50000
memsvc_wait_ack:
    ldr w10, [x23, #MB_ACK]
    cmp w10, w24
    b.eq memsvc_got_ack
    adrp x11, g_tcb_array
    add x11, x11, :lo12:g_tcb_array
    mov x12, #TCB_SIZE
    mul x12, x22, x12
    add x11, x11, x12
    ldr w12, [x11, #TCB_STATE]
    cmp w12, #ST_EXITED
    b.eq memsvc_xfer_fail
    stp x9, xzr, [sp, #-16]!
    bl task_yield
    ldp x9, xzr, [sp], #16
    subs w9, w9, #1
    b.ne memsvc_wait_ack
    b memsvc_xfer_fail
memsvc_got_ack:
    ldr w0, [x23, #MB_STATUS]
    cbnz w0, memsvc_xfer_ret           // only persist good stores
    ldr w10, [x23, #MB_CMD]
    cmp w10, #1                        // MB_CMD still holds store/query
    b.ne memsvc_xfer_ret
    bl memsvc_persist_save             // write-through (#142)
    ldr w0, [x23, #MB_STATUS]          // save clobbered x0; reload status
memsvc_xfer_ret:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
memsvc_xfer_fail:
    mov x0, #-1
    b memsvc_xfer_ret

// memsvc_store(x0 = key, x1 = val) -> x0 = 0 ok, 1 not-found(n/a), 2 full, -1 transport.
.global memsvc_store
.type memsvc_store, @function
memsvc_store:
    mov w2, #1
    b memsvc_xfer

// memsvc_query(x0 = key) -> x0 = ptr to value (kernel VA in SHM PA
// window) on hit, -1 on miss/transport error.
.global memsvc_query
.type memsvc_query, @function
memsvc_query:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x1, xzr
    mov w2, #2
    bl memsvc_xfer
    cbnz x0, memsvc_query_miss
    bl memsvc_mb_pa
    add x0, x0, #MB_VAL
    b memsvc_query_ret
memsvc_query_miss:
    mov x0, #-1
memsvc_query_ret:
    ldp x29, x30, [sp], #16
    ret

.section .rodata
msg_memsvc_wake: .asciz "m"
msg_memsvc_bin: .asciz "memsvc.bin"
