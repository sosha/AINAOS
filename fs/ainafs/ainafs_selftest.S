#ifdef AFS_SELFTEST

    .section .bss
    .align 8
afs_st_wbuf:
    .skip 8192
afs_st_rbuf:
    .skip 4096
afs_st_case:
    .zero 8

    .section .rodata
afs_st_s_mount:    .asciz "AFS-SELFTEST: case0 mount "
afs_st_s_bounds:   .asciz "AFS-SELFTEST: partition/block bounds ok\r\n"
afs_st_s_journal:  .asciz "AFS-SELFTEST: journal replay ok\r\n"
afs_st_s_create:   .asciz "AFS-SELFTEST: case1 create "
afs_st_s_wdirect:  .asciz "AFS-SELFTEST: case2 write-direct "
afs_st_s_wind1:    .asciz "AFS-SELFTEST: case3 write-ind1 "
afs_st_s_wind2:    .asciz "AFS-SELFTEST: case4 write-ind2 "
afs_st_s_over:     .asciz "AFS-SELFTEST: case5 overwrite-head "
afs_st_s_rdirect:  .asciz "AFS-SELFTEST: case6 read-direct "
afs_st_s_rind1:    .asciz "AFS-SELFTEST: case7 read-ind1 "
afs_st_s_rind2:    .asciz "AFS-SELFTEST: case8 read-ind2 "
afs_st_s_unlink:   .asciz "AFS-SELFTEST: case9 unlink "
afs_st_s_reuse:    .asciz "AFS-SELFTEST: case10 reuse-ind2 "
afs_st_s_okline:   .asciz "ok\r\n"
afs_st_s_failline: .asciz "FAIL\r\n"
afs_st_s_pass:     .asciz "AFS-SELFTEST: PASS\r\n"
afs_st_s_fail:     .asciz "AFS-SELFTEST: FAIL\r\n"
afs_st_name_big:   .asciz "big.bin"
afs_st_name_r2:    .asciz "r2.bin"

    .section .text
    .align 4

    .type afs_st_set_case, @function
afs_st_set_case:
    adrp x1, afs_st_case
    add x1, x1, :lo12:afs_st_case
    str x0, [x1]
    ret
.size afs_st_set_case, . - afs_st_set_case

    .type afs_st_case_ok, @function
afs_st_case_ok:
    stp x29, x30, [sp, #-16]!
    adrp x0, afs_st_case
    add x0, x0, :lo12:afs_st_case
    ldr x0, [x0]
    bl uart_puts
    adr x0, afs_st_s_okline
    bl uart_puts
    ldp x29, x30, [sp], #16
    ret
.size afs_st_case_ok, . - afs_st_case_ok

    .type afs_st_fail, @function
afs_st_fail:
    adrp x0, afs_st_case
    add x0, x0, :lo12:afs_st_case
    ldr x0, [x0]
    bl uart_puts
    adr x0, afs_st_s_failline
    bl uart_puts
    adr x0, afs_st_s_fail
    bl uart_puts
    b afs_st_done
.size afs_st_fail, . - afs_st_fail

    .type afs_st_fill, @function
afs_st_fill:
    cbz x1, 2f
1:
    strb w2, [x0], #1
    subs x1, x1, #1
    b.ne 1b
2:
    ret
.size afs_st_fill, . - afs_st_fill

    .type afs_st_check, @function
afs_st_check:
    cbz x1, 3f
1:
    ldrb w3, [x0], #1
    cmp w3, w2
    b.ne 2f
    subs x1, x1, #1
    b.ne 1b
3:
    mov x0, #0
    ret
2:
    mov x0, #1
    ret
.size afs_st_check, . - afs_st_check

    .type afs_st_wbuf_addr, @function
afs_st_wbuf_addr:
    adrp x0, afs_st_wbuf
    add x0, x0, :lo12:afs_st_wbuf
    ret
.size afs_st_wbuf_addr, . - afs_st_wbuf_addr

    .type afs_st_rbuf_addr, @function
afs_st_rbuf_addr:
    adrp x0, afs_st_rbuf
    add x0, x0, :lo12:afs_st_rbuf
    ret
.size afs_st_rbuf_addr, . - afs_st_rbuf_addr

.global afs_write_selftest
.type afs_write_selftest, @function
afs_write_selftest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    adr x0, afs_st_s_mount
    bl afs_st_set_case
    mov x0, #0
    movz x1, #16384
    bl afs_mount
    cbnz x0, afs_st_fail

    // A truncated partition must not mount an FS whose superblock extends
    // beyond the caller-supplied sector range.
    mov x0, #0
    mov x1, #8                     // one 4 KiB FS block, image needs 2048
    bl afs_mount
    cmp x0, #-22                  // -EINVAL
    b.ne afs_st_fail

    // Mounted block helpers must reject the first block outside total_blocks
    // before issuing an MMC request.
    mov x0, #2048
    bl afs_st_rbuf_addr
    mov x1, x0
    bl afs_read_fs_block
    cmp x0, #-5                   // -EIO
    b.ne afs_st_fail
    mov x0, #2048
    bl afs_st_wbuf_addr
    mov x1, x0
    bl afs_write_fs_block
    cmp x0, #-5                   // -EIO
    b.ne afs_st_fail
    // The invalid mount probe clears mount state. Restore this self-test's
    // already validated mount before continuing the block-bound checks.
    mov x0, #1
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    str x0, [x9]
    adr x0, afs_st_s_bounds
    bl uart_puts
    bl afs_st_case_ok

    adr x0, afs_st_s_create
    bl afs_st_set_case
    mov x0, #2
    adr x1, afs_st_name_big
    mov x2, #7
    movz x3, #0x81A4
    bl afs_create
    tbnz x0, #63, afs_st_fail
    mov x19, x0
    bl afs_st_case_ok

    adr x0, afs_st_s_wdirect
    bl afs_st_set_case
    bl afs_st_wbuf_addr
    movz x1, #8192
    mov w2, #0xA5
    bl afs_st_fill
    bl afs_st_wbuf_addr
    mov x2, x0
    mov x0, x19
    mov x1, #0
    movz x3, #8192
    bl afs_write_file
    movz x4, #8192
    cmp x0, x4
    b.ne afs_st_fail
    bl afs_st_case_ok

    adr x0, afs_st_s_wind1
    bl afs_st_set_case
    bl afs_st_wbuf_addr
    movz x1, #8192
    mov w2, #0x5A
    bl afs_st_fill
    bl afs_st_wbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #49152
    movz x3, #8192
    bl afs_write_file
    movz x4, #8192
    cmp x0, x4
    b.ne afs_st_fail
    bl afs_st_case_ok

    adr x0, afs_st_s_wind2
    bl afs_st_set_case
    bl afs_st_wbuf_addr
    movz x1, #8192
    mov w2, #0xC3
    bl afs_st_fill
    bl afs_st_wbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #0x20C
    lsl x1, x1, #12
    movz x3, #8192
    bl afs_write_file
    movz x4, #8192
    cmp x0, x4
    b.ne afs_st_fail
    bl afs_st_case_ok

    adr x0, afs_st_s_over
    bl afs_st_set_case
    bl afs_st_wbuf_addr
    movz x1, #8192
    mov w2, #0x3C
    bl afs_st_fill
    bl afs_st_wbuf_addr
    mov x2, x0
    mov x0, x19
    mov x1, #0
    movz x3, #5000
    bl afs_write_file
    movz x4, #5000
    cmp x0, x4
    b.ne afs_st_fail
    bl afs_st_case_ok

    adr x0, afs_st_s_rdirect
    bl afs_st_set_case
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    mov x1, #0
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0x3C
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    mov x1, #4096
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #904
    mov w2, #0x3C
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_rbuf_addr
    add x0, x0, #904
    movz x1, #3192
    mov w2, #0xA5
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_case_ok

    adr x0, afs_st_s_rind1
    bl afs_st_set_case
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #49152
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0x5A
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #53248
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0x5A
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_case_ok

    adr x0, afs_st_s_rind2
    bl afs_st_set_case
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #0x20C
    lsl x1, x1, #12
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0xC3
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #0x20D
    lsl x1, x1, #12
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0xC3
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_case_ok

    adr x0, afs_st_s_unlink
    bl afs_st_set_case
    mov x0, #2
    adr x1, afs_st_name_big
    mov x2, #7
    bl afs_unlink
    cbnz x0, afs_st_fail
    mov x0, #2
    adr x1, afs_st_name_big
    mov x2, #7
    bl afs_lookup
    tbnz x0, #63, afs_st_case9_ok
    b afs_st_fail
afs_st_case9_ok:
    bl afs_st_case_ok

    adr x0, afs_st_s_reuse
    bl afs_st_set_case
    mov x0, #2
    adr x1, afs_st_name_r2
    mov x2, #6
    movz x3, #0x81A4
    bl afs_create
    tbnz x0, #63, afs_st_fail
    mov x19, x0
    bl afs_st_wbuf_addr
    mov x1, #4096
    mov w2, #0x77
    bl afs_st_fill
    bl afs_st_wbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #0x20C
    lsl x1, x1, #12
    mov x3, #4096
    bl afs_write_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x2, x0
    mov x0, x19
    movz x1, #0x20C
    lsl x1, x1, #12
    mov x3, #4096
    bl afs_read_file
    cmp x0, #4096
    b.ne afs_st_fail
    bl afs_st_rbuf_addr
    mov x1, #4096
    mov w2, #0x77
    bl afs_st_check
    cbnz x0, afs_st_fail
    bl afs_st_case_ok

    adr x0, afs_st_s_pass
    bl uart_puts

afs_st_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_write_selftest, . - afs_write_selftest

#endif
