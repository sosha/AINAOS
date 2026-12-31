// fs/vfs.S — Minimal portable VFS layer decoupling callers from AINA-FS / storage (#349).
// Backends implement vfs_ops (48 bytes, naturally aligned):
//   0x00 fn mount(ctx, block_ops*) -> w0
//   0x08 fn open(ctx, path_cstr, flags) -> w0 = fd (>=0) / -errno
//   0x10 fn read(ctx, fd, dst, len) -> x0 = bytes / -errno
//   0x18 fn write(ctx, fd, src, len) -> x0 = bytes / -errno
//   0x20 fn close(ctx, fd) -> w0
//   0x28 fn stat(ctx, path_cstr, out_size_u64) -> w0

.include "include/asm_macros.inc"
.include "include/errno.inc"

.equ VFS_OFF_MOUNT_U64,  0x00
.equ VFS_OFF_OPEN_U64,   0x08
.equ VFS_OFF_READ_U64,   0x10
.equ VFS_OFF_WRITE_U64,  0x18
.equ VFS_OFF_CLOSE_U64,  0x20
.equ VFS_OFF_STAT_U64,   0x28
.equ VFS_OPS_SIZE,       48

.section .bss
BSS_U64 g_vfs_root_ops
BSS_U64 g_vfs_root_ctx

.section .text

// vfs_mount_root(x0 = const struct vfs_ops *, x1 = ctx, x2 = block_ops*) -> w0
FUNC_BEGIN vfs_mount_root
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x20, x1
    cbz x19, 1f
    ldr x9, [x19, #VFS_OFF_MOUNT_U64]
    cbz x9, 2f
    mov x0, x20
    mov x1, x2
    blr x9
    cbnz w0, 3f
2:
    ADR_ABS x9, g_vfs_root_ops
    str x19, [x9]
    ADR_ABS x9, g_vfs_root_ctx
    str x20, [x9]
    mov w0, #E_OK
    b 3f
1:
    mov w0, #EINVAL
3:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
FUNC_END vfs_mount_root

// vfs_open(x0 = path_cstr, w1 = flags) -> w0 = fd / -errno
FUNC_BEGIN vfs_open
    ADR_ABS x9, g_vfs_root_ops
    ldr x10, [x9]
    cbz x10, 1f
    ldr x11, [x10, #VFS_OFF_OPEN_U64]
    cbz x11, 2f
    ADR_ABS x9, g_vfs_root_ctx
    mov x2, x1                       // flags
    mov x1, x0                       // path
    ldr x0, [x9]                     // ctx
    br x11
1:  mov w0, #ENODEV
    ret
2:  mov w0, #ENOSYS
    ret
FUNC_END vfs_open

// vfs_read(w0 = fd, x1 = dst, x2 = len) -> x0 = bytes / -errno
FUNC_BEGIN vfs_read
    ADR_ABS x9, g_vfs_root_ops
    ldr x10, [x9]
    cbz x10, 1f
    ldr x11, [x10, #VFS_OFF_READ_U64]
    cbz x11, 2f
    ADR_ABS x9, g_vfs_root_ctx
    mov x3, x2                       // len
    mov x2, x1                       // dst
    mov w1, w0                       // fd
    ldr x0, [x9]                     // ctx
    br x11
1:  mov x0, #ENODEV
    ret
2:  mov x0, #ENOSYS
    ret
FUNC_END vfs_read

// vfs_close(w0 = fd) -> w0
FUNC_BEGIN vfs_close
    ADR_ABS x9, g_vfs_root_ops
    ldr x10, [x9]
    cbz x10, 1f
    ldr x11, [x10, #VFS_OFF_CLOSE_U64]
    cbz x11, 2f
    ADR_ABS x9, g_vfs_root_ctx
    mov w1, w0                       // fd
    ldr x0, [x9]                     // ctx
    br x11
1:  mov w0, #ENODEV
    ret
2:  mov w0, #ENOSYS
    ret
FUNC_END vfs_close

// vfs_stat_size(x0 = path_cstr, x1 = out_size_u64) -> w0
FUNC_BEGIN vfs_stat_size
    ADR_ABS x9, g_vfs_root_ops
    ldr x10, [x9]
    cbz x10, 1f
    ldr x11, [x10, #VFS_OFF_STAT_U64]
    cbz x11, 2f
    ADR_ABS x9, g_vfs_root_ctx
    mov x2, x1                       // out_size
    mov x1, x0                       // path
    ldr x0, [x9]                     // ctx
    br x11
1:  mov w0, #ENODEV
    ret
2:  mov w0, #ENOSYS
    ret
FUNC_END vfs_stat_size
