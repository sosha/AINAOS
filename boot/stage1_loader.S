// boot/stage1_loader.S — Stage-2 validator, CRC32 checker, and cache loader (#105).
//
// Matches tools/stage2.py 32-byte header format:
//   0x00 u64 magic     ("AINA\0\0\0\0" = 0x00000000414E4941 LE)
//   0x08 u32 version   (1)
//   0x0C u32 entry     (< text_size)
//   0x10 u32 text_size
//   0x14 u32 data_size
//   0x18 u32 bss_size
//   0x1C u32 crc32     (ISO-HDLC over payload[0..text_size+data_size))

.equ S2_HDR_SIZE,   32
.equ S2_OFF_MAGIC,  0x00
.equ S2_OFF_VER,    0x08
.equ S2_OFF_ENTRY,  0x0C
.equ S2_OFF_TEXT,   0x10
.equ S2_OFF_DATA,   0x14
.equ S2_OFF_BSS,    0x18
.equ S2_OFF_CRC,    0x1C

.equ S2_CACHE_SCRATCH, 0x46000000
.equ S2_LOAD_ADDR,     0x46200000

.section .text
.align 4

// stage2_crc32(x0 = buf, x1 = len) -> w0 = ISO-HDLC CRC32
.global stage2_crc32
.type stage2_crc32, @function
stage2_crc32:
    mov w2, #0xFFFFFFFF
    movz w3, #0x8320
    movk w3, #0xEDB8, lsl #16
    mov x4, #0
1:
    cmp x4, x1
    b.hs 4f
    ldrb w5, [x0, x4]
    eor w2, w2, w5
    mov w6, #8
2:
    tst w2, #1
    lsr w2, w2, #1
    b.eq 3f
    eor w2, w2, w3
3:
    subs w6, w6, #1
    b.ne 2b
    add x4, x4, #1
    b 1b
4:
    mvn w0, w2
    ret

// stage2_validate_and_load(x0 = blob_ptr, x1 = max_bytes, x2 = dst_addr)
// Returns x0 = dst_addr + entry on success, or <0 on invalid header/bounds/CRC.
.global stage2_validate_and_load
.type stage2_validate_and_load, @function
stage2_validate_and_load:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                      // blob_ptr
    mov x20, x1                      // max_bytes
    mov x21, x2                      // dst_addr

    cmp x20, #S2_HDR_SIZE
    b.lo s2_bad_hdr

    // Check 8-byte magic "AINA\0\0\0\0"
    ldr w9, [x19, #S2_OFF_MAGIC]
    movz w10, #0x4941
    movk w10, #0x414E, lsl #16       // "AINA" little-endian 0x414E4941
    cmp w9, w10
    b.ne s2_bad_hdr
    ldr w9, [x19, #S2_OFF_MAGIC + 4]
    cbnz w9, s2_bad_hdr

    // Check version == 1
    ldr w9, [x19, #S2_OFF_VER]
    cmp w9, #1
    b.ne s2_bad_hdr

    ldr w22, [x19, #S2_OFF_ENTRY]    // entry
    ldr w23, [x19, #S2_OFF_TEXT]     // text_size
    ldr w24, [x19, #S2_OFF_DATA]     // data_size
    ldr w25, [x19, #S2_OFF_BSS]      // bss_size
    ldr w26, [x19, #S2_OFF_CRC]      // expected crc32

    // Bounds checks: text_size > 0, entry < text_size, S2_HDR_SIZE + payload <= max_bytes
    cbz w23, s2_bad_bounds
    cmp w22, w23
    b.hs s2_bad_bounds
    add x9, x23, x24                 // payload_size = text + data
    add x10, x9, #S2_HDR_SIZE
    cmp x10, x20
    b.hi s2_bad_bounds

    // Verify ISO-HDLC CRC32 of payload
    add x0, x19, #S2_HDR_SIZE
    mov x1, x9
    stp x9, xzr, [sp, #-16]!
    bl stage2_crc32
    ldp x9, xzr, [sp], #16
    cmp w0, w26
    b.ne s2_bad_crc

    // Copy text+data to dst_addr
    add x10, x19, #S2_HDR_SIZE
    mov x11, x21
    mov x12, #0
1:
    cmp x12, x9
    b.hs 2f
    ldrb w13, [x10, x12]
    strb w13, [x11, x12]
    add x12, x12, #1
    b 1b
2:
    // Zero trailing BSS
    add x11, x21, x9
    mov x12, #0
3:
    cmp x12, x25
    b.hs 4f
    strb wzr, [x11, x12]
    add x12, x12, #1
    b 3b
4:
    dsb ish
    ic iallu
    dsb ish
    isb

    add x0, x21, x22                 // return entry PC
    b s2_done

s2_bad_hdr:
    mov x0, #-1
    b s2_done
s2_bad_bounds:
    mov x0, #-2
    b s2_done
s2_bad_crc:
    mov x0, #-3
s2_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// load_stage2_from_cache() -> x0 = entry PC on valid CRC32 stage2, -1 on fallback.
// Compiled on all platforms (#105 boot wiring): without a GPT/'cache'
// partition (plain QEMU boot, stub base 0) every step fails cleanly to
// the -1 fallback path; QEMU tests point the MMC stub at a RAM GPT disk
// (STAGE2_BOOT_SELFTEST) to exercise the success path.
.global load_stage2_from_cache
.type load_stage2_from_cache, @function
load_stage2_from_cache:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    // Fail-stage diag (0=none yet, 1=mmc_init, 2=gpt_init, 3=cache
    // lookup, 4=header read/bounds, 5=payload read, 6=validate):
    // printed to the FB boot console by start.S on device (#105).
    adrp x9, g_s2_fail_stage
    add x9, x9, :lo12:g_s2_fail_stage
    str xzr, [x9]
#if defined(PLATFORM_MT6795) && defined(MMC_STAGE_NOTES)
    adr x0, s2n_in
    bl uart_puts
    bl fb_ui_render
#endif

    // Same bring-up pattern as expdb_init: probe eMMC (or QEMU stub),
    // then parse GPT, before any partition lookup.
    bl mmc_init
    cmp x0, #0
    b.ge 1f
    mov x9, #1
    adrp x10, g_s2_fail_stage
    add x10, x10, :lo12:g_s2_fail_stage
    str x9, [x10]
    b cache_fail
1:
    bl gpt_init
    cmp x0, #0
    b.ge 2f
    mov x9, #2
    adrp x10, g_s2_fail_stage
    add x10, x10, :lo12:g_s2_fail_stage
    str x9, [x10]
    b cache_fail
2:
    adr x0, cache_name
    mov x1, #5
    bl gpt_find_partition
    cmp x0, #0
    b.ge 3f
    mov x9, #3
    adrp x10, g_s2_fail_stage
    add x10, x10, :lo12:g_s2_fail_stage
    str x9, [x10]
    b cache_fail
3:
    mov x19, x0                      // cache_first_lba
#if defined(PLATFORM_MT6795) && defined(MMC_STAGE_NOTES)
    adr x0, s2n_gpt
    bl uart_puts
    bl fb_ui_render
#endif

    // Read header sector (512B) into S2_CACHE_SCRATCH
    movz x20, #(S2_CACHE_SCRATCH >> 16), lsl #16
    mov x0, x19
    mov x1, x20
    mov x2, #1
    bl mmc_read_block
    cmp x0, #1
    b.eq 4f
    mov x9, #4
    adrp x10, g_s2_fail_stage
    add x10, x10, :lo12:g_s2_fail_stage
    str x9, [x10]
    b cache_fail
4:
    mov x9, #4                       // bounds failures keep stage 4
    adrp x10, g_s2_fail_stage
    add x10, x10, :lo12:g_s2_fail_stage
    str x9, [x10]
#if defined(PLATFORM_MT6795) && defined(MMC_STAGE_NOTES)
    adr x0, s2n_hdr
    bl uart_puts
    bl fb_ui_render
#endif
    // Compute sector count from header payload size (capped at
    // 16 MiB = 32768 sectors; the full-kernel stage-2 image with
    // font atlases + LLM blobs is ~4 MiB, far past the old 1 MiB cap).
    ldr w9, [x20, #S2_OFF_TEXT]
    ldr w10, [x20, #S2_OFF_DATA]
    add x11, x9, x10
    add x11, x11, #(S2_HDR_SIZE + 511)
    lsr x11, x11, #9
    cmp x11, #32768
    b.hi cache_fail
    cbz x11, cache_fail

    // Read the payload straight to S2_LOAD_ADDR (the 1-sector header
    // peek above stays in scratch): the old scratch window between
    // S2_CACHE_SCRATCH and S2_LOAD_ADDR is only 2 MiB, too small to
    // stage a full-kernel image. stage2_validate_and_load then runs
    // in place (blob == dst; its copy loop is an identity copy) and
    // a CRC failure still falls back without ever branching here.
    mov x0, x19
    movz x1, #(S2_LOAD_ADDR >> 16), lsl #16
    mov x2, x11
    stp x11, xzr, [sp, #-16]!
    bl mmc_read_block
    ldp x11, xzr, [sp], #16
    cmp x0, x11
    b.eq 5f
    mov x9, #5
    adrp x10, g_s2_fail_stage
    add x10, x10, :lo12:g_s2_fail_stage
    str x9, [x10]
    b cache_fail
5:
    movz x0, #(S2_LOAD_ADDR >> 16), lsl #16
    lsl x1, x11, #9
    movz x2, #(S2_LOAD_ADDR >> 16), lsl #16
    bl stage2_validate_and_load
    cmp x0, #0
    b.ge cache_ret
    mov x9, #6
    adrp x10, g_s2_fail_stage
    add x10, x10, :lo12:g_s2_fail_stage
    str x9, [x10]
cache_fail:
    mov x0, #-1
cache_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section .bss
.align 8
.global g_s2_fail_stage
g_s2_fail_stage:
    .zero 8

.section .rodata
cache_name:
    .asciz "cache"
s2n_in:
    .asciz "S2 IN\r\n"
s2n_gpt:
    .asciz "S2 GPT\r\n"
s2n_hdr:
    .asciz "S2 HDR\r\n"
