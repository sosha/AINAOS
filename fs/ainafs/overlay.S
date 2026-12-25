// fs/ainafs/overlay.S — copy-up overlay primitives for AINA-FS (#184).
//
// This first layer keeps independent lower/upper root inode numbers. Lookup
// gives the upper directory precedence; writes to a lower regular file use
// afs_overlay_copy_up_root before modification. Nested path traversal and
// whiteouts remain a VFS integration step.

.equ OVL_ENOENT, -2
.equ OVL_EIO,    -5
.equ OVL_EINVAL, -22
.equ OVL_EISDIR, -21
.equ OVL_IFREG,  0x8000
.equ OVL_IFDIR,  0x4000
.equ OVL_FLAG_DIR, 1
.equ OVL_INODE_SIZE, 256
.equ OVL_CHUNK,   3584                 // keeps inode + scratch + result <= 4 KiB

.section .bss
.balign 8
.global g_ovl_mounted
g_ovl_mounted:
    .zero 8
.global g_ovl_lower_root
g_ovl_lower_root:
    .zero 8
.global g_ovl_upper_root
g_ovl_upper_root:
    .zero 8

.section .text
.align 4

// afs_overlay_mount(lower_root=x0, upper_root=x1) -> 0 / -errno.
// Both roots must be directories in the mounted AINA-FS instance.
.global afs_overlay_mount
.type afs_overlay_mount, @function
afs_overlay_mount:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    sub sp, sp, #OVL_INODE_SIZE
    mov x19, x0
    mov x20, x1
    cbz x19, ovl_mount_invalid
    cbz x20, ovl_mount_invalid
    mov x0, x19
    mov x1, sp
    bl afs_read_inode
    cbnz x0, ovl_mount_done
    ldrh w9, [sp, #0x1C]
    cmp w9, #OVL_FLAG_DIR
    b.ne ovl_mount_invalid
    mov x0, x20
    mov x1, sp
    bl afs_read_inode
    cbnz x0, ovl_mount_done
    ldrh w9, [sp, #0x1C]
    cmp w9, #OVL_FLAG_DIR
    b.ne ovl_mount_invalid
    adrp x9, g_ovl_lower_root
    add x9, x9, :lo12:g_ovl_lower_root
    str x19, [x9]
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    str x20, [x9]
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    mov x10, #1
    stlr x10, [x9]
    mov x0, #0
    b ovl_mount_done
ovl_mount_invalid:
    mov x0, #OVL_EINVAL
ovl_mount_done:
    add sp, sp, #OVL_INODE_SIZE
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_mount, . - afs_overlay_mount

// afs_overlay_lookup_at(lower_parent=x0, upper_parent=x1, name=x2, len=x3,
//                       out=x4) -> 0 / -errno.
// out: visible inode +0, origin +8 (0 upper/1 lower), lower inode +16,
//      upper inode +24. A .wh.<name> entry in upper hides lower.
.global afs_overlay_lookup_at
.type afs_overlay_lookup_at, @function
afs_overlay_lookup_at:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #256
    mov x19, x0                      // lower parent
    mov x20, x1                      // upper parent
    mov x21, x2                      // name
    mov x22, x3                      // length
    mov x23, x4                      // result
    cbz x21, ovl_lookup_invalid
    cbz x22, ovl_lookup_invalid
    cbz x23, ovl_lookup_invalid
    cmp x22, #251
    b.hi ovl_lookup_invalid
    str xzr, [x23]
    str xzr, [x23, #8]
    str xzr, [x23, #16]
    str xzr, [x23, #24]

    // Whiteout names use the conventional .wh.<basename> encoding.
    cbz x20, ovl_lookup_upper_done
    mov w9, #'.'
    strb w9, [sp]
    mov w9, #'w'
    strb w9, [sp, #1]
    mov w9, #'h'
    strb w9, [sp, #2]
    mov w9, #'.'
    strb w9, [sp, #3]
    // Copy basename after prefix, backwards-safe from the separate stack buf.
    mov x24, x22
ovl_lookup_wh_copy2:
    cbz x24, ovl_lookup_wh_search
    sub x24, x24, #1
    ldrb w9, [x21, x24]
    add x10, sp, #4
    strb w9, [x10, x24]
    b ovl_lookup_wh_copy2
ovl_lookup_wh_search:
    mov x0, x20
    mov x1, sp
    add x2, x22, #4
    bl afs_lookup
    cmp x0, #0
    b.ge ovl_lookup_hidden
    cmp x0, #OVL_ENOENT
    b.ne ovl_lookup_done
ovl_lookup_upper_done:
    cbz x20, ovl_lookup_lower
    mov x0, x20
    mov x1, x21
    mov x2, x22
    bl afs_lookup
    cmp x0, #0
    b.lt ovl_lookup_upper_missing
    str x0, [x23, #24]
    b ovl_lookup_lower
ovl_lookup_upper_missing:
    cmp x0, #OVL_ENOENT
    b.ne ovl_lookup_done
ovl_lookup_lower:
    cbz x19, ovl_lookup_choose
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl afs_lookup
    cmp x0, #0
    b.lt ovl_lookup_lower_missing
    str x0, [x23, #16]
    b ovl_lookup_choose
ovl_lookup_lower_missing:
    cmp x0, #OVL_ENOENT
    b.ne ovl_lookup_done
ovl_lookup_choose:
    ldr x24, [x23, #24]
    cbz x24, ovl_lookup_choose_lower
    str x24, [x23]
    str wzr, [x23, #8]
    mov x0, #0
    b ovl_lookup_done
ovl_lookup_choose_lower:
    ldr x24, [x23, #16]
    cbz x24, ovl_lookup_missing
    str x24, [x23]
    mov w9, #1
    str w9, [x23, #8]
    mov x0, #0
    b ovl_lookup_done
ovl_lookup_hidden:
    mov x0, #OVL_ENOENT
    b ovl_lookup_done
ovl_lookup_missing:
    mov x0, #OVL_ENOENT
    b ovl_lookup_done
ovl_lookup_invalid:
    mov x0, #OVL_EINVAL
ovl_lookup_done:
    add sp, sp, #256
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_lookup_at, . - afs_overlay_lookup_at

// afs_overlay_lookup_root(name=x0,len=x1,out=x2) -> 0 / -errno.
.global afs_overlay_lookup_root
.type afs_overlay_lookup_root, @function
afs_overlay_lookup_root:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    adrp x9, g_ovl_lower_root
    add x9, x9, :lo12:g_ovl_lower_root
    ldr x0, [x9]
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    ldr x1, [x9]
    mov x2, x19
    mov x3, x20
    mov x4, x21
    bl afs_overlay_lookup_at
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_lookup_root, . - afs_overlay_lookup_root

// afs_overlay_copy_up_at(lower_inode=x0, upper_parent=x1, name=x2, len=x3)
// -> upper inode / -errno. Copies regular files before returning writable.
.global afs_overlay_copy_up_at
.type afs_overlay_copy_up_at, @function
afs_overlay_copy_up_at:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #(OVL_INODE_SIZE + OVL_CHUNK + 16)
    mov x22, x0                      // lower inode
    mov x23, x1                      // upper parent
    mov x19, x2                      // name
    mov x20, x3                      // name length
    cbz x19, ovl_copy_invalid
    cbz x20, ovl_copy_invalid
    cbz x22, ovl_copy_invalid
    cbz x23, ovl_copy_invalid
    mov x0, x22
    mov x1, sp
    bl afs_read_inode
    cbnz x0, ovl_copy_done
    ldrh w24, [sp, #0]
    and w9, w24, #0xF000
    cmp w9, #OVL_IFREG
    b.ne ovl_copy_isdir
    ldr w25, [sp, #4]               // source length
    mov x0, x23
    mov x1, x19
    mov x2, x20
    mov w3, w24
    bl afs_create
    cmp x0, #0
    b.lt ovl_copy_done
    mov x26, x0                     // new upper inode
    mov x27, #0                     // byte offset
ovl_copy_loop:
    cmp x27, x25
    b.hs ovl_copy_success
    sub x28, x25, x27
    mov x9, #OVL_CHUNK
    cmp x28, x9
    csel x28, x28, x9, lo
    mov x0, x22
    mov x1, x27
    add x2, sp, #OVL_INODE_SIZE
    mov x3, x28
    bl afs_read_file
    cmp x0, x28
    b.ne ovl_copy_rollback
    mov x0, x26
    mov x1, x27
    add x2, sp, #OVL_INODE_SIZE
    mov x3, x28
    bl afs_write_file
    cmp x0, x28
    b.ne ovl_copy_rollback
    add x27, x27, x28
    b ovl_copy_loop
ovl_copy_success:
    mov x0, x26
    b ovl_copy_done
ovl_copy_rollback:
    mov x0, x23
    mov x1, x19
    mov x2, x20
    bl afs_unlink
    mov x0, #OVL_EIO
    b ovl_copy_done
ovl_copy_isdir:
    mov x0, #OVL_EISDIR
    b ovl_copy_done
ovl_copy_invalid:
    mov x0, #OVL_EINVAL
ovl_copy_done:
    add sp, sp, #(OVL_INODE_SIZE + OVL_CHUNK + 16)
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_copy_up_at, . - afs_overlay_copy_up_at

// Root convenience wrapper used by the initial syscall layer.
.global afs_overlay_copy_up_root
.type afs_overlay_copy_up_root, @function
afs_overlay_copy_up_root:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    sub sp, sp, #32
    mov x19, x0
    mov x20, x1
    mov x2, sp
    bl afs_overlay_lookup_root
    cbnz x0, ovl_copy_root_done
    ldr w9, [sp, #8]
    cbz w9, ovl_copy_root_upper
    ldr x0, [sp]
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    ldr x1, [x9]
    mov x2, x19
    mov x3, x20
    bl afs_overlay_copy_up_at
    b ovl_copy_root_done
ovl_copy_root_upper:
    ldr x0, [sp]
ovl_copy_root_done:
    add sp, sp, #32
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_copy_up_root, . - afs_overlay_copy_up_root

// afs_overlay_ensure_dir_at(lower_inode=x0,upper_parent=x1,name=x2,len=x3)
// -> upper directory inode / -errno. Creates an empty upper counterpart so
// later path components can continue resolving against both layers.
.global afs_overlay_ensure_dir_at
.type afs_overlay_ensure_dir_at, @function
afs_overlay_ensure_dir_at:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    sub sp, sp, #OVL_INODE_SIZE
    mov x19, x0                      // lower directory inode
    mov x20, x1                      // upper parent
    mov x21, x2                      // component name
    mov x22, x3                      // component length
    cbz x19, ovl_ensure_invalid
    cbz x20, ovl_ensure_invalid
    mov x0, x20
    mov x1, x21
    mov x2, x22
    bl afs_lookup
    cmp x0, #0
    b.ge ovl_ensure_done
    cmp x0, #OVL_ENOENT
    b.ne ovl_ensure_done
    mov x0, x19
    mov x1, sp
    bl afs_read_inode
    cbnz x0, ovl_ensure_done
    ldrh w23, [sp, #0]
    and w9, w23, #0xF000
    cmp w9, #OVL_IFDIR
    b.ne ovl_ensure_notdir
    mov x0, x20
    mov x1, x21
    mov x2, x22
    mov w3, w23
    bl afs_create
    b ovl_ensure_done
ovl_ensure_invalid:
    mov x0, #OVL_EINVAL
    b ovl_ensure_done
ovl_ensure_notdir:
    mov x0, #OVL_EISDIR
ovl_ensure_done:
    add sp, sp, #OVL_INODE_SIZE
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_ensure_dir_at, . - afs_overlay_ensure_dir_at

// afs_overlay_unlink_at(lower_parent=x0,upper_parent=x1,name=x2,len=x3)
// -> 0 / -errno. Lower entries are masked by an upper .wh.<name> file.
.global afs_overlay_unlink_at
.type afs_overlay_unlink_at, @function
afs_overlay_unlink_at:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    sub sp, sp, #544
    mov x19, x0                      // lower parent
    mov x20, x1                      // upper parent
    mov x21, x2                      // name
    mov x22, x3                      // name length
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    add x4, sp, #512
    bl afs_overlay_lookup_at
    cbnz x0, ovl_unlink_done
    ldr x24, [sp, #512]              // visible inode
    // Result is at sp+512: lower at +16, upper at +24.
    ldr x23, [sp, #528]
    ldr x25, [sp, #536]
    // Reject directory removal; directory whiteouts need empty-dir checks.
    mov x0, x24
    mov x1, sp
    bl afs_read_inode
    cbnz x0, ovl_unlink_done
    ldrh w9, [sp, #0x1C]
    cmp w9, #OVL_FLAG_DIR
    b.eq ovl_unlink_isdir
    cbz x20, ovl_unlink_rofs

    // Create the whiteout first so failure to remove an upper copy cannot
    // expose the lower file after a partial delete.
    cbz x23, ovl_unlink_remove_upper
    cmp x22, #251
    b.hi ovl_unlink_invalid
    mov w9, #'.'
    strb w9, [sp, #256]
    mov w9, #'w'
    strb w9, [sp, #257]
    mov w9, #'h'
    strb w9, [sp, #258]
    mov w9, #'.'
    strb w9, [sp, #259]
    mov x10, #0
ovl_unlink_name_loop:
    cmp x10, x22
    b.hs ovl_unlink_create_whiteout
    ldrb w11, [x21, x10]
    add x12, sp, #260
    strb w11, [x12, x10]
    add x10, x10, #1
    b ovl_unlink_name_loop
ovl_unlink_create_whiteout:
    mov x0, x20
    add x1, sp, #256
    add x2, x22, #4
    movz x3, #0x8180                 // IFREG | 0600
    bl afs_create
    cmp x0, #0
    b.lt ovl_unlink_done
ovl_unlink_remove_upper:
    cbz x25, ovl_unlink_success
    mov x0, x20
    mov x1, x21
    mov x2, x22
    bl afs_unlink
    b ovl_unlink_done
ovl_unlink_success:
    mov x0, #0
    b ovl_unlink_done
ovl_unlink_rofs:
    mov x0, #-30                     // -EROFS
    b ovl_unlink_done
ovl_unlink_isdir:
    mov x0, #OVL_EISDIR
    b ovl_unlink_done
ovl_unlink_invalid:
    mov x0, #OVL_EINVAL
ovl_unlink_done:
    add sp, sp, #544
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_unlink_at, . - afs_overlay_unlink_at

.global afs_overlay_unlink_root
.type afs_overlay_unlink_root, @function
afs_overlay_unlink_root:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    adrp x9, g_ovl_lower_root
    add x9, x9, :lo12:g_ovl_lower_root
    ldr x0, [x9]
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    ldr x1, [x9]
    mov x2, x19
    mov x3, x20
    bl afs_overlay_unlink_at
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_unlink_root, . - afs_overlay_unlink_root

// The standalone QEMU EL0 image excludes AINA-FS; keep its link self-contained.
// Real AINA-FS definitions override these weak -ENODEV fallbacks.
.weak afs_read_inode
.type afs_read_inode, @function
afs_read_inode:
    mov x0, #-19
    ret
.weak afs_lookup
.type afs_lookup, @function
afs_lookup:
    mov x0, #-19
    ret
.weak afs_create
.type afs_create, @function
afs_create:
    mov x0, #-19
    ret
.weak afs_unlink
.type afs_unlink, @function
afs_unlink:
    mov x0, #-19
    ret
