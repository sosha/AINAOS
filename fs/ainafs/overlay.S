// fs/ainafs/overlay.S — copy-up overlay primitives for AINA-FS (#184).
//
// Overlay helpers keep independent lower/upper inode paths and implement
// upper precedence, copy-up, whiteouts, and merged directory enumeration.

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
    cmp x19, x20
    b.eq ovl_mount_invalid
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    ldar x10, [x9]
    cbz x10, ovl_mount_validate
    adrp x10, g_ovl_lower_root
    add x10, x10, :lo12:g_ovl_lower_root
    ldr x10, [x10]
    cmp x10, x19
    b.ne ovl_mount_busy
    adrp x10, g_ovl_upper_root
    add x10, x10, :lo12:g_ovl_upper_root
    ldr x10, [x10]
    cmp x10, x20
    b.ne ovl_mount_busy
    mov x0, #0
    b ovl_mount_done
ovl_mount_validate:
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
    b ovl_mount_done
ovl_mount_busy:
    mov x0, #-16                     // -EBUSY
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
    cmp x0, #0
    b.lt ovl_ensure_done
    mov x24, x0                     // new upper directory
    mov w9, #'.'
    strb w9, [sp, #240]
    strb wzr, [sp, #241]
    strb w9, [sp, #242]
    strb w9, [sp, #243]
    strb wzr, [sp, #244]
    mov x0, x24
    add x1, sp, #240
    mov x2, #1
    mov x3, x24
    bl afs_add_dir_entry
    cbnz x0, ovl_ensure_done
    mov x0, x24
    add x1, sp, #242
    mov x2, #2
    mov x3, x20
    bl afs_add_dir_entry
    cbnz x0, ovl_ensure_done
    mov x0, x24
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

// afs_overlay_rmdir_at(lower_parent=x0, upper_parent=x1, name=x2, len=x3)
// -> 0 / -errno. Only logically empty directories are removed. An upper
// directory containing hidden whiteout records is kept as -ENOTEMPTY so we
// never orphan its allocated children; lower-only directories are masked by
// a whiteout in the upper parent.
.global afs_overlay_rmdir_at
.type afs_overlay_rmdir_at, @function
afs_overlay_rmdir_at:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    sub sp, sp, #4096
    sub sp, sp, #512
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    add x4, sp, #4096
    bl afs_overlay_lookup_at
    cbnz x0, ovl_rmdir_done
    ldr x23, [sp, #4096]             // visible inode
    ldr x24, [sp, #4120]             // upper inode
    mov x0, x23
    add x1, sp, #4096
    add x1, x1, #256
    bl afs_read_inode
    cbnz x0, ovl_rmdir_done
    ldrh w9, [sp, #4352 + 0x1C]
    cmp w9, #OVL_FLAG_DIR
    b.ne ovl_rmdir_notdir
    ldr x0, [sp, #4112]              // lower inode of the dir being removed
    mov x1, x24                      // its upper inode (0 when absent)
    mov x2, sp
    mov x3, #64
    bl afs_overlay_read_dir
    cmp x0, #0
    b.lt ovl_rmdir_done
    cbnz x0, ovl_rmdir_notempty
    cbz x20, ovl_rmdir_rofs
    cbz x24, ovl_rmdir_whiteout
    // Refuse to detach an upper directory while it still owns hidden entries.
    mov x0, x24
    mov x1, sp
    mov x2, #4096
    bl afs_read_dir
    cmp x0, #0
    b.lt ovl_rmdir_done
    cbnz x0, ovl_rmdir_notempty
    mov x0, x20
    mov x1, x21
    mov x2, x22
    bl afs_unlink
    cbnz x0, ovl_rmdir_done
ovl_rmdir_whiteout:
    ldr x9, [sp, #4112]              // lower inode
    cbz x9, ovl_rmdir_success
    cmp x22, #251
    b.hi ovl_rmdir_invalid
    mov w9, #'.'
    strb w9, [sp, #256]
    mov w9, #'w'
    strb w9, [sp, #257]
    mov w9, #'h'
    strb w9, [sp, #258]
    mov w9, #'.'
    strb w9, [sp, #259]
    mov x10, #0
ovl_rmdir_name_loop:
    cmp x10, x22
    b.hs ovl_rmdir_make_whiteout
    ldrb w11, [x21, x10]
    add x12, sp, #260
    strb w11, [x12, x10]
    add x10, x10, #1
    b ovl_rmdir_name_loop
ovl_rmdir_make_whiteout:
    mov x0, x20
    add x1, sp, #256
    add x2, x22, #4
    movz x3, #0x8180
    bl afs_create
    cmp x0, #0
    b.lt ovl_rmdir_done
ovl_rmdir_success:
    mov x0, #0
    b ovl_rmdir_done
ovl_rmdir_notdir:
    mov x0, #-20                     // -ENOTDIR
    b ovl_rmdir_done
ovl_rmdir_notempty:
    mov x0, #-39                     // -ENOTEMPTY
    b ovl_rmdir_done
ovl_rmdir_rofs:
    mov x0, #-30                     // -EROFS
    b ovl_rmdir_done
ovl_rmdir_invalid:
    mov x0, #OVL_EINVAL
ovl_rmdir_done:
    add sp, sp, #512
    add sp, sp, #4096
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_rmdir_at, . - afs_overlay_rmdir_at

// afs_overlay_read_dir(lower=x0, upper=x1, out=x2, cap=x3)
// -> bytes / -errno. Output is a stream of 64-byte AINA-FS dirents.
// Upper entries win, .wh.* entries are hidden, and lower entries hidden by
// an upper entry or whiteout are omitted. The bounded 4 KiB layer snapshots
// match the syscall's bounded readdir contract.
.global afs_overlay_read_dir
.type afs_overlay_read_dir, @function
afs_overlay_read_dir:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #4096
    sub sp, sp, #4096
    sub sp, sp, #32
    mov x19, x0                      // lower directory (0 if absent)
    mov x20, x1                      // upper directory (0 if absent)
    mov x21, x2                      // output
    mov x22, x3                      // output capacity
    mov x23, #0                      // bytes emitted
    cbz x21, ovl_rd_invalid
    cbz x22, ovl_rd_invalid
    cmp x22, #4096
    b.hi ovl_rd_invalid
    and x9, x22, #63
    cbnz x9, ovl_rd_invalid
    cbz x20, ovl_rd_lower_snapshot
    mov x0, x20
    mov x1, sp
    mov x2, #4096
    bl afs_read_dir
    cmp x0, #0
    b.lt ovl_rd_done
    mov x24, x0                      // upper byte count
    mov x25, #0
ovl_rd_upper_loop:
    cmp x25, x24
    b.hs ovl_rd_lower_snapshot
    add x26, sp, x25                 // current upper record
    ldrb w9, [x26]
    cmp w9, #'.'
    b.ne ovl_rd_upper_emit
    ldrb w9, [x26, #1]
    cmp w9, #'w'
    b.ne ovl_rd_upper_emit
    ldrb w9, [x26, #2]
    cmp w9, #'h'
    b.ne ovl_rd_upper_emit
    ldrb w9, [x26, #3]
    cmp w9, #'.'
    b.eq ovl_rd_upper_next
ovl_rd_upper_emit:
    add x9, x23, #64
    cmp x9, x22
    b.hi ovl_rd_lower_snapshot
    add x27, x21, x23
    mov x28, #0
ovl_rd_copy_upper:
    cmp x28, #64
    b.hs ovl_rd_upper_added
    ldrb w9, [x26, x28]
    strb w9, [x27, x28]
    add x28, x28, #1
    b ovl_rd_copy_upper
ovl_rd_upper_added:
    add x23, x23, #64
ovl_rd_upper_next:
    add x25, x25, #64
    b ovl_rd_upper_loop
ovl_rd_lower_snapshot:
    cbz x19, ovl_rd_success
    mov x0, x19
    add x1, sp, #4096
    mov x2, #4096
    bl afs_read_dir
    cmp x0, #0
    b.lt ovl_rd_done
    mov x24, x0                      // lower byte count
    mov x25, #0
ovl_rd_lower_loop:
    cmp x25, x24
    b.hs ovl_rd_success
    add x26, sp, #4096
    add x26, x26, x25
    ldrb w9, [x26]
    cmp w9, #'.'
    b.ne ovl_rd_consider_lower
    ldrb w9, [x26, #1]
    cmp w9, #'w'
    b.ne ovl_rd_consider_lower
    ldrb w9, [x26, #2]
    cmp w9, #'h'
    b.ne ovl_rd_consider_lower
    ldrb w9, [x26, #3]
    cmp w9, #'.'
    b.eq ovl_rd_lower_next
ovl_rd_consider_lower:
    cbz x20, ovl_rd_lower_emit
    mov x27, #0                      // bounded name length
ovl_rd_name_len:
    cmp x27, #56
    b.hs ovl_rd_check_upper
    ldrb w9, [x26, x27]
    cbz w9, ovl_rd_check_upper
    add x27, x27, #1
    b ovl_rd_name_len
ovl_rd_check_upper:
    cbz x27, ovl_rd_lower_emit
    mov x0, x19
    mov x1, x20
    mov x2, x26
    mov x3, x27
    add x4, sp, #8192
    bl afs_overlay_lookup_at
    cmp x0, #0
    b.ne ovl_rd_lower_next           // absent or whiteouted
    ldr w9, [sp, #8200]
    cbz w9, ovl_rd_lower_next        // upper shadow
ovl_rd_lower_emit:
    add x9, x23, #64
    cmp x9, x22
    b.hi ovl_rd_success
    add x27, x21, x23
    mov x28, #0
ovl_rd_copy_lower:
    cmp x28, #64
    b.hs ovl_rd_lower_added
    ldrb w9, [x26, x28]
    strb w9, [x27, x28]
    add x28, x28, #1
    b ovl_rd_copy_lower
ovl_rd_lower_added:
    add x23, x23, #64
ovl_rd_lower_next:
    add x25, x25, #64
    b ovl_rd_lower_loop
ovl_rd_success:
    mov x0, x23
    b ovl_rd_done
ovl_rd_invalid:
    mov x0, #OVL_EINVAL
ovl_rd_done:
    add sp, sp, #32
    add sp, sp, #4096
    add sp, sp, #4096
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_read_dir, . - afs_overlay_read_dir

// afs_overlay_rename_at(args=x0) -> 0 / -errno. args is eight u64s:
// old lower/upper parent, old name/len, new lower/upper parent, new name/len.
// Existing destinations are rejected. Lower regular files copy up before
// rename; lower directory trees are rejected with -EXDEV because recursive
// copy-up is intentionally not implicit.
.global afs_overlay_rename_at
.type afs_overlay_rename_at, @function
afs_overlay_rename_at:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #576
    mov x19, x0                      // argument block
    ldr x0, [x19]
    ldr x1, [x19, #8]
    ldr x2, [x19, #16]
    ldr x3, [x19, #24]
    mov x4, sp
    bl afs_overlay_lookup_at
    cbnz x0, ovl_rename_done
    ldr x20, [sp]                    // visible source
    ldr x21, [sp, #16]               // lower source, if present
    ldr x22, [sp, #24]               // upper source, if present
    ldr x23, [x19, #40]              // new upper parent
    cbz x23, ovl_rename_rofs
    ldr x0, [x19, #32]
    mov x1, x23
    ldr x2, [x19, #48]
    ldr x3, [x19, #56]
    add x4, sp, #32
    bl afs_overlay_lookup_at
    cbz x0, ovl_rename_exists
    cmn x0, #2                       // -ENOENT
    b.ne ovl_rename_done
    // Refuse a target which is currently hidden by a whiteout. Keeping that
    // whiteout would hide the moved upper entry.
    ldr x24, [x19, #56]
    cmp x24, #251
    b.hi ovl_rename_invalid
    mov w9, #'.'
    strb w9, [sp, #96]
    mov w9, #'w'
    strb w9, [sp, #97]
    mov w9, #'h'
    strb w9, [sp, #98]
    mov w9, #'.'
    strb w9, [sp, #99]
    mov x25, #0
ovl_rename_wh_check_copy:
    cmp x25, x24
    b.hs ovl_rename_wh_check
    ldr x26, [x19, #48]
    ldrb w9, [x26, x25]
    add x10, sp, #100
    strb w9, [x10, x25]
    add x25, x25, #1
    b ovl_rename_wh_check_copy
ovl_rename_wh_check:
    mov x0, x23
    add x1, sp, #96
    add x2, x24, #4
    bl afs_lookup
    cmp x0, #0
    b.ge ovl_rename_exists
    cmn x0, #2
    b.ne ovl_rename_done
    mov x0, x20
    add x1, sp, #288
    bl afs_read_inode
    cbnz x0, ovl_rename_done
    ldrh w9, [sp, #288 + 0x1C]
    cmp w9, #OVL_FLAG_DIR
    b.ne ovl_rename_file
    cbz x22, ovl_rename_exdev
    cbnz x21, ovl_rename_exdev
ovl_rename_file:
    cbz x22, ovl_rename_copyup
    mov x27, x22                     // upper source inode
    b ovl_rename_move
ovl_rename_copyup:
    cbz x21, ovl_rename_exdev
    ldr x0, [sp, #16]                // source inode from old result
    ldr x1, [x19, #8]                // old upper parent
    ldr x2, [x19, #16]
    ldr x3, [x19, #24]
    bl afs_overlay_copy_up_at
    cmp x0, #0
    b.lt ovl_rename_done
    mov x27, x0
ovl_rename_move:
    ldr x0, [x19, #8]
    ldr x1, [x19, #16]
    ldr x2, [x19, #24]
    mov x3, x23
    ldr x4, [x19, #48]
    ldr x5, [x19, #56]
    bl afs_rename
    cbnz x0, ovl_rename_done
    cbz x21, ovl_rename_success
    // Mask lower source after the move. Roll back the upper rename if the
    // marker cannot be allocated so the old name remains visible.
    ldr x24, [x19, #24]
    cmp x24, #251
    b.hi ovl_rename_rollback
    mov w9, #'.'
    strb w9, [sp, #96]
    mov w9, #'w'
    strb w9, [sp, #97]
    mov w9, #'h'
    strb w9, [sp, #98]
    mov w9, #'.'
    strb w9, [sp, #99]
    mov x25, #0
ovl_rename_wh_make_copy:
    cmp x25, x24
    b.hs ovl_rename_wh_make
    ldr x26, [x19, #16]
    ldrb w9, [x26, x25]
    add x10, sp, #100
    strb w9, [x10, x25]
    add x25, x25, #1
    b ovl_rename_wh_make_copy
ovl_rename_wh_make:
    ldr x0, [x19, #8]
    add x1, sp, #96
    add x2, x24, #4
    movz x3, #0x8180
    bl afs_create
    cmp x0, #0
    b.lt ovl_rename_rollback
ovl_rename_success:
    mov x0, #0
    b ovl_rename_done
ovl_rename_rollback:
    mov x0, x23
    ldr x1, [x19, #48]
    ldr x2, [x19, #56]
    ldr x3, [x19, #8]
    ldr x4, [x19, #16]
    ldr x5, [x19, #24]
    bl afs_rename
    mov x0, #-5
    b ovl_rename_done
ovl_rename_exists:
    mov x0, #-17                     // -EEXIST
    b ovl_rename_done
ovl_rename_rofs:
    mov x0, #-30                     // -EROFS
    b ovl_rename_done
ovl_rename_exdev:
    mov x0, #-18                     // -EXDEV
    b ovl_rename_done
ovl_rename_invalid:
    mov x0, #OVL_EINVAL
ovl_rename_done:
    add sp, sp, #576
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_rename_at, . - afs_overlay_rename_at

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
.weak afs_add_dir_entry
.type afs_add_dir_entry, @function
afs_add_dir_entry:
    mov x0, #-19
    ret
.weak afs_read_dir
.type afs_read_dir, @function
afs_read_dir:
    mov x0, #-19
    ret
