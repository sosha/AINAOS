// include/errno.inc — Single negative error-code table for kernel, lib, and EL0.

.ifndef AINAOS_ERRNO_INC
.equ AINAOS_ERRNO_INC, 1

.equ E_OK,       0
.equ EPERM,     -1
.equ ENOENT,    -2
.equ ESRCH,     -3
.equ EIO,       -5
.equ EBADF,     -9
.equ ECHILD,   -10
.equ EAGAIN,   -11
.equ ENOMEM,   -12
.equ EFAULT,   -14
.equ EBUSY,    -16
.equ ENODEV,   -19
.equ EISDIR,   -21
.equ EINVAL,   -22
.equ EMFILE,   -24
.equ ENOSPC,   -28
.equ ERANGE,   -34
.equ ENOSYS,   -38
.equ ETIMEDOUT,-110

.endif
