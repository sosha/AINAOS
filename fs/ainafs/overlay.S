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

// afs_overlay_lookup_root(name=x0,len=x1,out=x2) -> 0 / -errno.
// out: +0 inode u64, +8 origin u32 (0 upper, 1 lower).
.global afs_overlay_lookup_root
.type afs_overlay_lookup_root, @function
afs_overlay_lookup_root:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x19, ovl_lookup_invalid
    cbz x20, ovl_lookup_invalid
    cbz x21, ovl_lookup_invalid
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    ldar x9, [x9]
    cbz x9, ovl_lookup_invalid
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    ldr x22, [x9]
    mov x0, x22
    mov x1, x19
    mov x2, x20
    bl afs_lookup
    cmp x0, #0
    b.ge ovl_lookup_upper
    cmp x0, #OVL_ENOENT
    b.ne ovl_lookup_done
    adrp x9, g_ovl_lower_root
    add x9, x9, :lo12:g_ovl_lower_root
    ldr x22, [x9]
    mov x0, x22
    mov x1, x19
    mov x2, x20
    bl afs_lookup
    cmp x0, #0
    b.lt ovl_lookup_done
    str x0, [x21]
    mov w9, #1
    str w9, [x21, #8]
    mov x0, #0
    b ovl_lookup_done
ovl_lookup_upper:
    str x0, [x21]
    str wzr, [x21, #8]
    mov x0, #0
    b ovl_lookup_done
ovl_lookup_invalid:
    mov x0, #OVL_EINVAL
ovl_lookup_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size afs_overlay_lookup_root, . - afs_overlay_lookup_root

// afs_overlay_copy_up_root(name=x0,len=x1) -> upper inode / -errno.
// Copies a lower regular file completely before returning its writable upper
// inode. Existing upper files are returned unchanged.
.global afs_overlay_copy_up_root
.type afs_overlay_copy_up_root, @function
afs_overlay_copy_up_root:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #(OVL_INODE_SIZE + OVL_CHUNK + 16)
    mov x19, x0                      // name
    mov x20, x1                      // name length
    add x21, sp, #(OVL_INODE_SIZE + OVL_CHUNK) // lookup result
    cbz x19, ovl_copy_invalid
    cbz x20, ovl_copy_invalid
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl afs_overlay_lookup_root
    cbnz x0, ovl_copy_done
    ldr x22, [x21]
    ldr w9, [x21, #8]
    cbz w9, ovl_copy_existing
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    ldr x23, [x9]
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
ovl_copy_existing:
    mov x0, x22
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
.size afs_overlay_copy_up_root, . - afs_overlay_copy_up_root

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
